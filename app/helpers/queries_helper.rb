module QueriesHelper
  # One value of a query's answer: a term in the project's namespaces links to its page, others show their
  # name (asking the store about each value of a long answer would take a request each).
  def answer_cell(value)
    case value
    when nil then ""
    when RDF::Literal then answer_literal(value)
    when RDF::Node then tag.span("_:#{value.id}", class: "muted")
    else
      ontology_view.member?(value) ? ref(ontology_view.node(value)) : tag.code(current_project.compact(value))
    end
  end

  private

  def answer_literal(value)
    note = if value.language? then value.language.to_s
           elsif value.datatype? && value.datatype != RDF::XSD.string then current_project.compact(value.datatype)
           end
    safe_join([value.to_s, (tag.span(note, class: "lang") if note)], " ")
  end
end
