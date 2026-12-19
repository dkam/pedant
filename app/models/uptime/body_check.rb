# What a monitor expects of an http answer's body: text in it (expect_body),
# values at JSON paths (expect_json, ADR 0022), and the number it reads
# (value.json, ADR 0047). An http check judges its own answer with it, and a
# reader the answer its monitor got (ADR 0052).
class Uptime::BodyCheck
  def initialize(options)
    @expect_body = options["expect_body"]
    @expect_json = options["expect_json"]
    @value_path = options.dig("value", "json")
  end

  # Whether there's anything to check, so the body needs reading.
  def reads_body? = [ @expect_body, @expect_json, @value_path ].any?
  def value? = @value_path.present?

  # What's wrong with the body, if anything, then the number it holds.
  def call(body)
    problem = problem(body)
    # Read even when the body is wrong some other way, so its history has no
    # gap.
    value, value_problem = value(body) if value?
    [ problem || value_problem, value ]
  end

  # What expect_body or expect_json find wrong with the body, if anything.
  def problem(body)
    if @expect_body && !body.to_s.b.include?(@expect_body.b)
      "Body doesn't contain #{@expect_body.inspect}"
    elsif @expect_json
      json_problem(body)
    end
  end

  # The number at the value's path, and what's wrong if there isn't one.
  def value(body)
    found = find(@value_path, JSON.parse(body.to_s))
    if found.nil? then [ nil, "#{@value_path} is missing" ]
    elsif found.first.is_a?(Numeric) && found.first.to_f.finite? then [ found.first, nil ]
    else [ nil, "#{@value_path} is #{found.first.to_json}, not a number" ]
    end
  rescue JSON::ParserError
    [ nil, "Body isn't JSON" ]
  end

  private
    # The first path whose value isn't the expected one, if any.
    def json_problem(body)
      document = JSON.parse(body.to_s)
      @expect_json.each do |path, expected|
        found = find(path, document)
        return "#{path} is missing" if found.nil?
        return "#{path} is #{found.first.to_json}, expected #{expected.to_json}" unless found.first == expected
      end
      nil
    rescue JSON::ParserError
      "Body isn't JSON"
    end

    # What's at a path in a JSON document, in an array of its own since it may
    # be nil; or nil if there's nothing. A path is keys and array indexes
    # joined with dots: workers.0.alive.
    def find(path, document)
      path.split(".").reduce([ document ]) do |(node), step|
        if node.is_a?(Hash) && node.key?(step) then [ node[step] ]
        elsif node.is_a?(Array) && step.match?(/\A\d+\z/) && step.to_i < node.size then [ node[step.to_i] ]
        else break nil
        end
      end
    end
end
