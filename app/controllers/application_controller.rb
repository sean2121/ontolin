class ApplicationController < ActionController::Base
  include OntologyContext

  helper_method :proposals_in, :current_project, :current_project?, :project_name, :project_names, :ui_lang, :render_mode, :label_props, :llm_model, :theme, :scope, :ontology_view, :outline

  rescue_from Ontolin::Error do |e|
    if request.get?
      redirect_to root_path, alert: e.message
    else
      render turbo_stream: turbo_stream.update("error", partial: "shared/error", locals: { message: e.message }), status: :unprocessable_entity
    end
  end

  private

  def current_project?
    project_name.present?
  end

  def render_mode
    cookies[:render] == "label" ? "label" : "name"
  end

  # Kept per browser as "project/ontology"; it holds only while that project is open.
  def scope
    return @scope if defined?(@scope)
    project, name = cookies[:scope].to_s.split("/", 2)
    @scope = (current_project.ontology(name) if project == project_name && name)
  end

  # Where proposed changes are shown: "page" (the main pane, where a diff has room) or "chat" (the assistant's log).
  def proposals_in
    cookies[:proposals] == "chat" ? "chat" : "page"
  end

  # "light" or "dark"; nil follows the system.
  def theme
    cookies[:theme].to_s[/\A(light|dark)\z/]
  end

  def llm_model
    cookies[:model].to_s[Ontolin::LLM::MODEL_ID]
  end

  # Stored as IRIs, so the same choice works in every project.
  def label_props
    @label_props ||= cookies[:label_props].to_s.split.first(8).map { |iri| RDF::URI(iri) }.presence
  end
end
