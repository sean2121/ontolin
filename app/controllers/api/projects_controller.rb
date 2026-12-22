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

    def index
      render(json: project_names)
    end

    def create
      b = body
      WRITE_LOCK.synchronize { Ontolin::Project.create(data_dir, b["name"].to_s, base: b["base"].to_s.strip.presence) }
      render json: { ok: true }
    end

    def tree
      render(json: { base: current_project.base, **outline.trees })
    end

    def ontologies
      render json: {
        ontologies: current_project.ontologies.map { |o| { name: o.name, file: o.location, iri: o.ontology_iri.to_s, readonly: o.readonly?, main: o.equal?(current_project.main), imports: o.imports.map(&:to_s) } },
        missing_imports: current_project.missing_imports.map(&:to_s)
      }
    end

    def entity
      render(json: ontology_view.entity(current_project.resolve(params[:id])))
    end

    def search
      render(json: ontology_view.search(params[:q]))
    end

    def validation
      issues = checks.flat_map(&:issues).map do |issue|
        { level: issue.level, rule: issue.rule, message: issue.message, terms: issue.terms.map { |term| current_project.compact(term) } }
      end
      render json: { issues: issues }
    end

    def preview
      render(json: { changes: changes_for(body["ops"]) })
    end

    def apply
      render(json: { changes: apply_ops(body["ops"]) })
    end

    def ask
      text = body["text"].to_s.strip
      return render(json: { error: "text is required" }, status: :bad_request) if text.empty?
      result = Ontolin::LLM.propose(ontology_view.listing, text, model: llm_model, history: body["history"])
      render json: { summary: result["summary"], terms: known_terms(result["terms"]), changes: changes_for(result["ops"]) }
    end

    def undo
      WRITE_LOCK.synchronize { current_project.undo }
      render json: { ok: true }
    end

    def redo
      WRITE_LOCK.synchronize { current_project.redo }
      render json: { ok: true }
    end

    def import
      ontology = WRITE_LOCK.synchronize do
        current_project.import_turtle(request.raw_post.force_encoding("UTF-8"), folder: params[:folder].presence || "ontologies", name: params[:name])
      end
      render json: { ok: true, ontology: ontology.name, file: ontology.location }
    end

    def export
      ontology = params[:ontology].present? ? current_project.ontology(params[:ontology]) : current_project.main
      raise Ontolin::Error, "no ontology named #{params[:ontology]}" unless ontology
      send_data ontology.to_turtle, type: "text/turtle", filename: "#{ontology.name}.ttl"
    end

    private

    def body
      JSON.parse(request.raw_post.presence || "{}")
    end

    def ui_lang
      params[:lang].presence || super
    end

    def render_mode
      params[:render] == "label" ? "label" : "name"
    end

    # "model" in the body or the query of /ask
    def llm_model
      (params[:model] || body["model"]).to_s[Ontolin::LLM::MODEL_ID]
    end

    # ?label_props=skos:altLabel,rdfs:label
    def scope
      (current_project.ontology(params[:scope].to_s) if params[:scope].present?)
    end

    def label_props
      params[:label_props].to_s.split(",").filter_map { |id| current_project.resolve(id) }.presence
    end

    def require_api_content_type
      head :unsupported_media_type unless %w[application/json text/turtle].include?(request.media_type)
    end
  end
end
