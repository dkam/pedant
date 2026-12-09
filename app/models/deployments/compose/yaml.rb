# A compose file's YAML, read as compose reads it. Compose is YAML 1.2, where
# an unquoted 22:22 is a string: a published port 22. Psych follows YAML 1.1
# and reads it as a base-60 number, 80520, so a port mapping would vanish
# (docs/learnings/yaml.md). Otherwise it's YAML.safe_load with aliases.
module Deployments::Compose::Yaml
  class Scanner < Psych::ScalarScanner
    BASE_60 = /\A[-+]?[0-9][0-9_]*(:[0-5]?[0-9]){1,2}(\.[0-9_]*)?\z/

    def tokenize(string)
      string.match?(BASE_60) ? string : super
    end
  end

  def self.load(text, filename:)
    document = Psych.parse(text, filename: filename) or return nil
    class_loader = Psych::ClassLoader::Restricted.new([], [])
    Psych::Visitors::ToRuby.new(Scanner.new(class_loader), class_loader).accept(document)
  end
end
