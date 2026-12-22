class EntitiesController < ApplicationController
  rescue_from Ontolin::Error do |e|
    next redirect_to(root_path, alert: e.message) unless project_names.include?(project_name)
    @message = e.message
    render :missing, status: :not_found
  end

  def show
    entity = ontology_view.entity(current_project.resolve(params[:term] || params[:id]))
    @page = EntityPage.new(entity, ui_lang, full_graph: params[:graph] == "all")
    @issues = checks.flat_map { |check| check.issues_about(RDF::URI(@page.iri)) }
    # Open the tree down to this term after in-page navigation or an edit, not on a plain page load.
    @reveal = turbo_frame_request? || flash[:reveal]
  end
end
