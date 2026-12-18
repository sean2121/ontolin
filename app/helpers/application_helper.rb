module ApplicationHelper
  # Terms are addressed by prefixed name; a full IRI (no declared prefix) cannot be a path segment.
  def e_path(id, **params)
    id.include?("/") ? lookup_project_entities_path(current_project, term: id, **params) : project_entity_path(current_project, id, **params)
  end

  # Link to a term, shown in the main pane.
  def ref(node, css = "ref")
    link_to node[:label], e_path(node[:id]), class: css, title: node[:iri], data: { turbo_frame: "main" }
  end

  def dot(kind) = tag.i(class: "dot #{kind}")

  def dot_for(kinds)
    kind = kinds.first.to_s
    dot(kind.include?("property") ? "property" : kind.presence || "other")
  end

  # An RDF term: literal, named term, or blank node.
  def term(t)
    if t.key?(:literal)
      tag.span { safe_join([t[:literal], (tag.span(t[:lang], class: "lang") if t[:lang].present?)]) }
    elsif t.key?(:id)
      ref(t)
    else
      tag.span(t[:blank], class: "muted")
    end
  end

  # A property a class can have: name, range, and the superclass it comes from when inherited.
  def prop_row(pr)
    parts = [ref(pr)]
    if (range = pr[:range])
      parts << tag.span("→", class: "punct") << (range[:id].start_with?("xsd:") ? tag.code(range[:id]) : ref(range))
    end
    parts << tag.span("from", class: "muted") << ref(pr[:from]) if pr[:from]
    tag.span(safe_join(parts, " "), class: "expr")
  end

  # One class expression in Manchester syntax: named terms are links, keywords are highlighted.
  def expr(tokens)
    parts = tokens.map do |t|
      if t.key?(:kw) then tag.span(t[:kw], class: "kw")
      elsif t.key?(:text) then tag.span(t[:text], class: "punct")
      elsif t.key?(:id) then ref(t)
      else tag.span(t[:literal], class: "num")
      end
    end
    tag.span(safe_join(parts), class: "expr")
  end
end
