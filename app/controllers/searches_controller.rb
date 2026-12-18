class SearchesController < ApplicationController
  def show
    @query = params[:q].to_s.strip
    @hits = @query.empty? ? nil : ontology_view.search(@query)
  end
end
