module ApplicationHelper
  # Terms are addressed by prefixed name; a full IRI (no declared prefix) cannot be a path segment.
  def e_path(id, **params)
    id.include?("/") ? lookup_project_entities_path(current_project, term: id, **params) : project_entity_path(current_project, id, **params)
  end

  # The same term in the project it is included from.
  def included_entity_path(page)
    id = Ontolin::Project.open(Rails.configuration.x.data_dir, page.included_from).compact(RDF::URI(page.iri))
    id.include?("/") ? lookup_project_entities_path(page.included_from, term: id) : project_entity_path(page.included_from, id)
  end

  # Link to a term, shown in the main pane.
  def ref(node, css = "ref")
    link_to node[:label], e_path(node[:id]), class: css, title: node[:iri], data: { turbo_frame: "main" }
  end

  # Prefixed names in a sentence (archi:Relationships, :Customer) that name a term here become links to it.
  def link_terms(text)
    graph = current_project.view_graph
    parts = text.to_s.split(/((?<![\w\/:])(?:[A-Za-z][\w-]*)?:[A-Za-z_][\w-]*)/)
    safe_join(parts.each_with_index.map do |part, i|
      uri = (current_project.resolve(part) rescue nil) if i.odd?
      uri && graph.has_subject?(uri) ? ref(ontology_view.node(uri)) : part
    end)
  end

  # The assistant's log of one project; it stays in place while moving around that project.
  def chat_log_id = "chat-log-#{current_project.name}"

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
