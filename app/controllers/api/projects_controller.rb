module Api
  # JSON API over the same engine as the pages.
  class ProjectsController < ActionController::API
    include OntologyContext

    # Browsers cannot send these content types cross-site without a CORS preflight,
    # so another site open in the same browser cannot post edits to a local ontolin.
    before_action :require_api_content_type, if: -> { request.post? }

    rescue_from(Ontolin::Error) { |e| render json: { error: e.message }, status: :unprocessable_entity }
    rescue_from(JSON::ParserError) { render json: { error: "invalid JSON body" }, status: :bad_request }

    def config_info
      render json: { provider: Ontolin::LLM.provider, model: Ontolin::LLM.model, actions: Ontolin::Ops::ACTIONS }
    end

    def index = render(json: project_names)

    def create
      b = body
      WRITE_LOCK.synchronize { Ontolin::Project.create(data_dir, b["name"].to_s, base: b["base"].to_s.strip.presence) }
      render json: { ok: true }
    end

    def tree = render(json: { base: current_project.base, **outline.trees })

    def entity = render(json: ontology_view.entity(current_project.resolve(params[:id])))

    def search = render(json: ontology_view.search(params[:q]))

    def preview = render(json: { changes: changes_for(body["ops"]) })

    def apply = render(json: { changes: apply_ops(body["ops"]) })

    def ask
      text = body["text"].to_s.strip
      return render(json: { error: "text is required" }, status: :bad_request) if text.empty?
      result = Ontolin::LLM.propose(ontology_view.listing, text, model: llm_model)
      render json: { summary: result["summary"], terms: known_terms(result["terms"]), changes: changes_for(result["ops"]) }
    end

    def undo
      WRITE_LOCK.synchronize { current_project.undo }
      render json: { ok: true }
    end

    def import
      WRITE_LOCK.synchronize { current_project.import_turtle(request.raw_post.force_encoding("UTF-8")) }
      render json: { ok: true }
    end

    def export
      send_data current_project.to_turtle, type: "text/turtle", filename: "#{current_project.name}.ttl"
    end

    private

    def body = JSON.parse(request.raw_post.presence || "{}")

    def ui_lang = params[:lang].presence || super

    def render_mode = params[:render] == "label" ? "label" : "name"

    # "model" in the body or the query of /ask
    def llm_model = (params[:model] || body["model"]).to_s[Ontolin::LLM::MODEL_ID]

    # ?label_props=skos:altLabel,rdfs:label
    def label_props = params[:label_props].to_s.split(",").filter_map { |id| current_project.resolve(id) }.presence

    def require_api_content_type
      head :unsupported_media_type unless %w[application/json text/turtle].include?(request.media_type)
    end
  end
end
