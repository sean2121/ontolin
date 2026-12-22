require "json"
require "net/http"
require "uri"

module Ontolin
  # Turns a natural-language request into edit ops (see Ops::ACTIONS).
  # LLM_PROVIDER=openai    -> OpenAI or any OpenAI-compatible server (OPENAI_BASE_URL, e.g. Ollama/vLLM)
  # LLM_PROVIDER=anthropic -> Claude via the official SDK
  module LLM
    NULLABLE = { anyOf: [{ type: "string" }, { type: "null" }] }.freeze

    SCHEMA = {
      type: "object",
      additionalProperties: false,
      required: %w[summary terms ops],
      properties: {
        summary: { type: "string" },
        terms: { type: "array", items: { type: "string" } },
        ops: {
          type: "array",
          items: {
            type: "object",
            additionalProperties: false,
            required: Ops::FIELDS,
            properties: {
              action: { type: "string", enum: Ops::ACTIONS.keys },
              subject: { type: "string" },
              **(Ops::FIELDS - %w[action subject]).to_h { |f| [f.to_sym, NULLABLE] }
            }
          }
        }
      }
    }.freeze

    SYSTEM = <<~PROMPT.freeze
      You edit a lightweight ontology (SKOS + a small subset of OWL) on behalf of a domain expert.
      You also answer questions about it.
      Reply only with a JSON object: "summary" (one or two sentences, in the user's language), "terms" and "ops" (edit operations).

      Allowed actions and their fields (unused fields must be null):
      #{Ops::ACTIONS.map { |k, v| "- #{k}: #{v}" }.join("\n")}

      Rules:
      - Do only what the user asked. Do not add extra classes, properties or definitions they did not mention.
      - Reuse existing entities from the current ontology; never create a duplicate of something that exists under another id.
      - Ids: classes and concepts in UpperCamelCase English (Customer), properties in lowerCamelCase (hasCustomer, corporateNumber),
        written without a prefix (they go in the project namespace). External terms use prefixes (xsd:string, skos:Concept) or full IRIs.
      - Labels and definitions are written in the user's language with the matching lang tag (e.g. "ja", "en").
      - Use SKOS concepts (add_concept, add_broader, add_alt_label) when the user talks about terms, vocabulary, synonyms or term hierarchies.
        Use OWL classes and properties when the user describes kinds of things with attributes and relationships (data structure).
        If the project already uses one style for the topic, follow it.
      - Order ops so that an entity is created before it is referenced.
      - If the user asks a question about the ontology instead of requesting a change, answer it in "summary" from the current
        ontology only and return no ops. Write the entities you mention by their exact ids from the listing (archi:Relationships, :Customer).
        Prefer the most general entity that answers the question, and say so when the ontology does not answer it.
      - "terms": the ids of existing entities the user will want to open next and that the summary does not name already,
        most relevant first, at most 5. Usually empty: a general answer, a confirmation or a remark needs none.
        Empty when you return ops.
      - Earlier turns of the conversation may come before the request: your replies appear there as the JSON you returned.
        Use them to understand references such as "that one", "the second" or "undo that". Proposed ops may not have been
        applied; the current ontology in the last message is what exists now.
      - If a change request is ambiguous or cannot be expressed with these actions, return no ops and ask a short question in "summary".
    PROMPT

    module_function

    def provider
      ENV.fetch("LLM_PROVIDER") { ENV["ANTHROPIC_API_KEY"] && !ENV["OPENAI_API_KEY"] ? "anthropic" : "openai" }
    end

    MODEL_ID = %r{\A[\w.:/-]{1,100}\z}
    # OpenAI lists every kind of model; these are not for chat.
    NOT_CHAT = /embedding|audio|realtime|tts|transcribe|image|search|instruct|moderation/
    MODELS_TTL = 600

    # The model to use: the reader's choice when given, else the configured default.
    def model(choice = nil)
      return choice if choice.to_s.match?(MODEL_ID)
      provider == "anthropic" ? ENV.fetch("ANTHROPIC_MODEL", "claude-opus-5-5") : ENV.fetch("OPENAI_MODEL", "gpt-4.1-mini")
    end

    # Models the provider offers, newest first, asked from its API and kept for a while.
    # Only the default when there is no key or the list cannot be fetched.
    def models
      key = [provider, ENV["OPENAI_BASE_URL"], ENV["OPENAI_API_KEY"].to_s[-6..], ENV["ANTHROPIC_API_KEY"].to_s[-6..]]
      cached = @models
      return cached[:list] if cached && cached[:key] == key && Time.now - cached[:at] < cached[:ttl]
      list, ttl = begin
        [([model] + (provider == "anthropic" ? anthropic_models : openai_models)).uniq, MODELS_TTL]
      rescue StandardError
        [[model], 60]
      end
      @models = { key: key, at: Time.now, ttl: ttl, list: list }
      list
    end

    def openai_models
      base = ENV.fetch("OPENAI_BASE_URL", "https://api.openai.com/v1").chomp("/")
      official = URI(base).host == "api.openai.com"
      return [] if official && ENV["OPENAI_API_KEY"].to_s.empty?
      rows = get_json("#{base}/models", "Authorization" => ("Bearer #{ENV['OPENAI_API_KEY']}" if ENV["OPENAI_API_KEY"])).fetch("data")
      rows = rows.select { |m| m["id"].match?(/\A(gpt-|o\d|chatgpt-)/) && !m["id"].match?(NOT_CHAT) } if official
      rows.sort_by { |m| -m["created"].to_i }.map { |m| m["id"] }
    end

    def anthropic_models
      return [] if ENV["ANTHROPIC_API_KEY"].to_s.empty?
      get_json("https://api.anthropic.com/v1/models?limit=100", "x-api-key" => ENV["ANTHROPIC_API_KEY"], "anthropic-version" => "2023-06-01")
        .fetch("data").map { |m| m["id"] }
    end

    def get_json(url, headers)
      uri = URI(url)
      req = Net::HTTP::Get.new(uri, headers.compact)
      res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", open_timeout: 3, read_timeout: 6) { |h| h.request(req) }
      raise Error, "listing models failed: #{res.code}" unless res.is_a?(Net::HTTPSuccess)
      JSON.parse(res.body)
    end

    # Only well-formed exchanges, the latest few, each cut to a sane length.
    def earlier(history)
      Array(history).last(HISTORY_TURNS).flat_map do |h|
        user, assistant = h.is_a?(Hash) ? h.values_at("user", "assistant") : nil
        next [] unless user.is_a?(String) && assistant.is_a?(String) && !user.strip.empty? && !assistant.strip.empty?
        [{ role: "user", content: user[0, HISTORY_CHARS] }, { role: "assistant", content: assistant[0, HISTORY_CHARS] }]
      end
    end

    def user_message(listing, request)
      <<~MSG
        Current ontology (one entity per line; ":" is the project namespace):
        #{listing.empty? ? '(empty)' : listing}

        Request:
        #{request}
      MSG
    end

    HISTORY_TURNS = 8
    HISTORY_CHARS = 4000

    # history: earlier exchanges of the conversation, oldest first: [{ "user" => ..., "assistant" => ... }].
    def propose(listing, request, model: nil, history: nil)
      model = self.model(model)
      turns = earlier(history) + [{ role: "user", content: user_message(listing, request) }]
      text = provider == "anthropic" ? call_anthropic(turns, model) : call_openai(turns, model)
      result = JSON.parse(text)
      raise Error, "LLM returned an unexpected shape" unless result.is_a?(Hash) && result["ops"].is_a?(Array)
      result["terms"] = Array(result["terms"]).grep(String)
      result
    rescue JSON::ParserError
      raise Error, "LLM did not return valid JSON"
    end

    # OpenAI itself is called through the Responses API (newer models such as gpt-5.5 may be offered only there);
    # other OpenAI-compatible servers (OPENAI_BASE_URL) through chat completions, which they all have.
    def call_openai(turns, model)
      base = ENV.fetch("OPENAI_BASE_URL", "https://api.openai.com/v1").chomp("/")
      return openai_responses(base, turns, model) if URI(base).host == "api.openai.com"
      data = post_openai("#{base}/chat/completions",
                         model: model,
                         messages: [{ role: "system", content: SYSTEM }, *turns],
                         response_format: { type: "json_schema", json_schema: { name: "ontology_edits", strict: true, schema: SCHEMA } })
      choice = data.dig("choices", 0, "message") || {}
      raise Error, "model refused: #{choice['refusal']}" if choice["refusal"]
      choice["content"].to_s
    end

    def openai_responses(base, turns, model)
      data = post_openai("#{base}/responses",
                         model: model, instructions: SYSTEM, input: turns,
                         text: { format: { type: "json_schema", name: "ontology_edits", strict: true, schema: SCHEMA } })
      raise Error, "response was cut off (#{data.dig('incomplete_details', 'reason')})" if data["status"] == "incomplete"
      parts = Array(data["output"]).select { |o| o["type"] == "message" }.flat_map { |o| Array(o["content"]) }
      refusal = parts.find { |c| c["type"] == "refusal" }
      raise Error, "model refused: #{refusal['refusal']}" if refusal
      parts.select { |c| c["type"] == "output_text" }.map { |c| c["text"] }.join
    end

    def post_openai(url, **body)
      uri = URI(url)
      req = Net::HTTP::Post.new(uri, "Content-Type" => "application/json")
      req["Authorization"] = "Bearer #{ENV['OPENAI_API_KEY']}" if ENV["OPENAI_API_KEY"]
      req.body = body.to_json
      res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https", read_timeout: 300) { |h| h.request(req) }
      data = JSON.parse(res.body) rescue {}
      raise Error, "OpenAI error #{res.code}: #{data.dig('error', 'message') || res.body[0, 300]}" unless res.is_a?(Net::HTTPSuccess)
      data
    end

    def call_anthropic(turns, model)
      require "anthropic"
      client = Anthropic::Client.new
      msg = client.messages.create(
        model: model,
        max_tokens: 16_000,
        system_: SYSTEM,
        messages: turns,
        output_config: { format: { type: "json_schema", schema: SCHEMA } }
      )
      raise Error, "model refused (#{msg.stop_details&.category})" if msg.stop_reason == :refusal
      raise Error, "response was cut off (max_tokens)" if msg.stop_reason == :max_tokens
      msg.content.select { |b| b.type == :text }.map(&:text).join
    rescue Anthropic::Errors::APIStatusError => e
      raise Error, "Anthropic error #{e.status}: #{e.message}"
    rescue Anthropic::Errors::APIConnectionError => e
      raise Error, "Anthropic connection error: #{e.message}"
    end
  end
end
