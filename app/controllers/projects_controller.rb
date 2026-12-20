class ProjectsController < ApplicationController
  def index
    names = project_names
    name = [params[:open], cookies[:project]].find { |n| names.include?(n) } || names.first
    redirect_to project_path(name) if name
  end

  def show
    cookies[:project] = { value: current_project.name, expires: 1.year }
    @outline = outline
  end

  def create
    name = params[:name].to_s.strip
    WRITE_LOCK.synchronize { Ontolin::Project.create(data_dir, name, base: params[:base].to_s.strip.presence) }
    redirect_to project_path(name), status: :see_other
  end

  # Preferences: Names or Labels (also the sidebar switch), the annotation properties labels come from,
  # in order, and the language model for plain-language edits.
  def display
    cookies[:render] = { value: params[:mode] == "label" ? "label" : "name", expires: 1.year }
    if params[:props]
      iris = params[:props].to_unsafe_h.sort_by { |i, _| i.to_i }.filter_map { |_, id| current_project.resolve(id)&.to_s }.uniq
      iris.empty? ? cookies.delete(:label_props) : cookies[:label_props] = { value: iris.join(" "), expires: 1.year }
    end
    if params.key?(:theme)
      %w[light dark].include?(params[:theme]) ? cookies[:theme] = { value: params[:theme], expires: 1.year } : cookies.delete(:theme)
    end
    cookies[:proposals] = { value: params[:proposals] == "chat" ? "chat" : "page", expires: 1.year } if params.key?(:proposals)
    if params.key?(:model)
      model = params[:model].to_s[Ontolin::LLM::MODEL_ID]
      model.nil? || model == Ontolin::LLM.model ? cookies.delete(:model) : cookies[:model] = { value: model, expires: 1.year }
    end
    redirect_back fallback_location: project_path(current_project), status: :see_other
  end

  # Work in one ontology of the project (its terms only; new terms go there), or in all of them.
  def work_in
    name = params[:ontology].to_s
    if current_project.ontology(name)
      cookies[:scope] = { value: "#{current_project.name}/#{name}", expires: 1.year }
    else
      cookies.delete(:scope)
    end
    redirect_to project_path(current_project), status: :see_other
  end

  def import
    file = params[:file]
    raise Ontolin::Error, "choose a Turtle file to import" unless file.respond_to?(:read)
    WRITE_LOCK.synchronize do
      current_project.import_turtle(file.read.force_encoding("UTF-8"), folder: params[:folder].presence || "ontologies", name: params[:name])
    end
    redirect_to project_path(current_project), status: :see_other
  end

  def add_ontology
    WRITE_LOCK.synchronize { current_project.add_ontology(params[:name], base: params[:base]) }
    redirect_to project_path(current_project), status: :see_other
  end

  # One ontology as Turtle (the main one unless another is named), or the whole project as a zip archive.
  def export
    return send_data(current_project.to_zip, type: "application/zip", filename: "#{current_project.name}.zip") if params[:format] == "zip"
    ontology = params[:ontology].present? ? current_project.ontology(params[:ontology]) : current_project.main
    raise Ontolin::Error, "no ontology named #{params[:ontology]}" unless ontology
    send_data ontology.to_turtle, type: "text/turtle", filename: "#{ontology.name}.ttl"
  end
end
