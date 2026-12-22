# The terms that match a text: as the list under the search box, and as JSON for the fields that complete a term's id.
class SearchesController < ApplicationController
  def show
    @query = params[:q].to_s.strip
    @hits = @query.empty? ? nil : ontology_view.search(@query)
    respond_to do |format|
      format.html
      format.json { render json: suggestions }
    end
  end

  private

  # Each hit by its id, with its label (also when the pages show names) and what it is.
  def suggestions
    labels = Ontolin::View.new(current_project, lang: ui_lang, render: "label", label_props: label_props, scope: scope)
    (@hits || []).map do |hit|
      { id: hit[:id], label: labels.node(current_project.resolve(hit[:id]))[:label], kinds: hit[:kinds] }
    end
  end
end
