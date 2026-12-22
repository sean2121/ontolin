# A read-only SPARQL query over the project, and its answer as a table.
class QueriesController < ApplicationController
  SHOWN = 1000
  EXAMPLE = <<~SPARQL.freeze
    SELECT ?class ?label
    WHERE {
      ?class a owl:Class .
      OPTIONAL { ?class rdfs:label ?label }
    }
    ORDER BY ?class
    LIMIT 100
  SPARQL

  def show
    @text = params[:q].presence || EXAMPLE
    @answer = current_project.sparql(@text) if params[:q].present?
  rescue Ontolin::Error => e
    @error = e.message
  end
end
