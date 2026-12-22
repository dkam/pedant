# What git says each host should run: the union of every source's
# .doco-cd.<host>.yml (ADR 0030), with the images each stack's compose files
# name. Read at the commit each source last synced, never from the working
# tree, and worked out when asked rather than stored, since git holds intent
# (ADR 0032).
#
# Read as doco-cd reads it (wiki/docs/Deploy-Settings.md): one stack per YAML
# document, from the top of the repo (DEPLOY_CONFIG_BASE_DIR left at /), with
# its working_dir, compose_files, env_files, environment and profiles. Its
# compose files are read as compose reads them, by Deployments::Compose.
#
# A problem in a file is reported and the rest is still read, as monitors.yml
# is: one source's mistake hides none of another's stacks.
class Deployments::Desired
  DEPLOY_FILE = /\A\.doco-cd\.(?<host>[^\/]+)\.ya?ml\z/
  UNTARGETED = /\A\.doco-cd\.ya?ml\z/
  COMPOSE_FILES = %w[ compose.yaml compose.yml docker-compose.yml docker-compose.yaml ].freeze
  ENV_FILES = %w[ .env ].freeze
  ENCRYPTED = /\.sops\./

  Host = Data.define(:name, :stacks)
  # working_dir and compose_files are paths from the top of the source's repo.
  # services are Compose::Services, and claims what the stack takes on its
  # host that no other stack can also have (Compose::Claims).
  Stack = Data.define(:host, :name, :source, :file, :working_dir, :compose_files, :services, :notes, :claims)
  # Which commit was read from each source, or why nothing was.
  # settled is whether its deploy files were read, or it has none to read:
  # false if it hasn't synced yet, its commit is gone from the checkout, or git
  # couldn't read a remote's checkout. A path source with no commit isn't a git
  # checkout, so it has none.
  Read = Data.define(:source, :commit_sha, :note, :settled)

  def initialize(sources = Source.order(:name))
    @sources = sources
  end

  def hosts
    read
    @hosts
  end

  def reads
    read
    @reads
  end

  # What's wrong in the files: each a sentence naming the source and file.
  def problems
    read
    @problems
  end

  # Whether what the host's deploy files declare is all known: every source's
  # were read (Read#settled), and none of the host's, nor their compose
  # files, has a problem. doco-cd doesn't deploy a stack with one, so what
  # runs is as it was, and only Pedant's reading of it is missing.
  def settled_on?(host) = reads.all?(&:settled) && !@hosts_with_problems.include?(host)

  # The folders in a source that have a compose file and that no deploy file
  # deploys: stacks started by hand, or no longer in use. Like monitors.yml
  # files, not the ones in hidden folders.
  def undeployed(source)
    deployed = hosts.flat_map(&:stacks).select { |stack| stack.source == source }.map(&:working_dir)
    @files.fetch(source, []).reject { |path| path.match?(/(\A|\/)\./) || COMPOSE_FILES.exclude?(File.basename(path)) }
      .map { |path| File.dirname(path) }.uniq.sort
      .reject { |folder| Pathname(folder).ascend.any? { |path| deployed.include?(path.to_s) } }
  end

  private
    def read
      return if @reads

      @reads, @problems, @files, stacks, host_names, @hosts_with_problems = [], [], {}, [], Set.new, Set.new
      @sources.each do |source|
        read, files = read_source(source)
        @reads << read
        @files[source] = files.to_a
        files&.each do |file|
          if file.match?(UNTARGETED)
            @problems << "#{source.name}: #{file} names no host, so its stacks aren't shown. Name it .doco-cd.<host>.yml"
          elsif (match = DEPLOY_FILE.match(file))
            host_names << match[:host]
            found, problems = stacks_in(source, read.commit_sha, files, match[:host], file)
            stacks.concat found
            @problems.concat problems
            @hosts_with_problems << match[:host] if problems.any?
          end
        end
      end

      stacks = mark_duplicates(stacks)
      @hosts = host_names.sort.map do |host|
        Host.new(name: host, stacks: stacks.select { |stack| stack.host == host }.sort_by { |stack| [ stack.name, stack.source.name ] })
      end
    end

    # The source's commit and the files in it, or a note saying why there's
    # nothing to read. Not a problem in git: a source with only monitors needn't
    # be a git checkout.
    def read_source(source)
      commit = source.commit_sha
      unread = ->(note, settled: false) { [ Read.new(source: source, commit_sha: nil, note: note, settled: settled), nil ] }
      return unread.("Not synced yet") unless source.synced_at
      return unread.("Git couldn't read its checkout, so its deploy files aren't read") if commit.nil? && source.remote?
      return unread.("Not a git checkout, so its deploy files aren't read", settled: true) unless commit

      files = source.checkout.files(commit)
      note = "Synced at #{commit.first(7)}, which is no longer in the checkout. The next sync reads it again" unless files
      [ Read.new(source: source, commit_sha: commit, note: note, settled: !files.nil?), files&.to_set ]
    end

    # The file's stacks, and its problems, each naming the source and file.
    def stacks_in(source, commit, files, host, file)
      problems = []
      documents = YAML.safe_load_stream(source.checkout.read(commit, file).to_s, filename: file, aliases: true)
      stacks = documents.each_with_index.filter_map do |settings, index|
        stack_for(source, commit, files, host, file, settings, index, problems) unless settings.nil?
      end
      [ stacks, problems.map { |problem| "#{source.name}: #{file}: #{problem}" } ]
    rescue Psych::Exception => error
      [ [], [ "#{source.name}: #{file}: #{error.message}" ] ]
    end

    # The stack, or nil if the file doesn't say enough to show one. What would
    # stop doco-cd deploying it goes in problems; what Pedant can't see, such
    # as an encrypted value, goes in the stack's notes.
    def stack_for(source, commit, files, host, file, settings, index, problems)
      refuse = ->(problem) { problems << problem and nil }
      return refuse.("stack #{index + 1} isn't a map of settings") unless settings.is_a?(Hash)

      name = settings["name"]
      return refuse.("stack #{index + 1} has no name") unless name.is_a?(String) && name.present?

      working_dir = in_repo(settings.fetch("working_dir", ".").to_s)
      return refuse.("#{name}: working_dir #{settings["working_dir"]} is outside the repo") unless working_dir

      stack = Stack.new(host: host, name: name, source: source, file: file, working_dir: working_dir, compose_files: [], services: [], notes: [],
        claims: [])
      if settings["repository_url"].present?
        stack.with(notes: [ "Deploys from #{settings["repository_url"]}, which Pedant doesn't read" ])
      elsif enabled?(settings["auto_discovery"])
        stack.with(notes: [ "Auto-discovery finds its stacks under #{working_dir}/, which Pedant doesn't read yet" ])
      else
        stack_problems = []
        stack = with_services(stack, settings, commit, files, stack_problems)
        problems.concat stack_problems.map { |problem| "#{name}: #{problem}" }
        stack
      end
    end

    def with_services(stack, settings, commit, files, problems)
      paths = Array(settings["compose_files"] || COMPOSE_FILES).filter_map { |compose| in_repo(stack.working_dir, compose.to_s) }.select { |path| files.include?(path) }
      problems << "no compose file in #{stack.working_dir}/" if paths.empty?

      env_notes, env_problems = [], []
      compose = Deployments::Compose.new(stack.source.checkout, commit, paths, profiles: Array(settings["profiles"]),
        variables: -> { variables_for(stack, settings, commit, files, env_notes, env_problems) })
      problems.concat compose.problems + env_problems
      stack.with(compose_files: paths, services: compose.services, claims: compose.claims, notes: compose.notes + env_notes)
    end

    # Where compose's variables come from, as doco-cd passes them: its
    # env_files in order, then its environment. Only read once a value in a
    # compose file has a variable in it.
    def variables_for(stack, settings, commit, files, notes, problems)
      variables = Deployments::Variables.new
      explicit = settings.key?("env_files")
      Array(settings["env_files"] || ENV_FILES).each do |entry|
        path = in_repo(stack.working_dir, entry.to_s)
        if path.nil? || !files.include?(path)
          # doco-cd ignores a missing .env, but not a file the deploy names.
          problems << "env file #{entry} isn't in the repo" if explicit
        elsif path.match?(ENCRYPTED)
          variables.add_encrypted(stack.source.checkout.read(commit, path).to_s)
          notes << "#{path} is encrypted: an image that uses a variable from it is shown as written, and a port or name that does isn't checked for collisions"
        else
          variables.add_plaintext(stack.source.checkout.read(commit, path).to_s)
        end
      end
      (settings["environment"].is_a?(Hash) ? settings["environment"] : {}).each { |name, value| variables.set(name, value) }
      variables
    end

    # A stack declared more than once is a clash of its name
    # (Deployments::Clashes), and each declaration says so.
    def mark_duplicates(stacks)
      declared = stacks.map { |stack| [ stack.host, stack.name ] }.tally
      stacks.map { |stack| declared[[ stack.host, stack.name ]] > 1 ? stack.with(notes: stack.notes + [ "Declared more than once for #{stack.host}" ]) : stack }
    end

    # The path from the top of the repo, or nil if it leaves the repo.
    def in_repo(*parts)
      path = Pathname.new(File.join(*parts)).cleanpath.to_s
      path unless path.start_with?("/") || path == ".." || path.start_with?("../")
    end

    def enabled?(setting) = setting == true || (setting.is_a?(Hash) && setting["enabled"] == true)
end
