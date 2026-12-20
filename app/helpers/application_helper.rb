module ApplicationHelper
  # Terms are addressed by prefixed name; a full IRI (no declared prefix) cannot be a path segment.
  def e_path(id, **params)
    id.include?("/") ? lookup_project_entities_path(current_project, term: id, **params) : project_entity_path(current_project, id, **params)
  end

  # Link to a term, shown in the main pane.
  def ref(node, css = "ref")
    link_to node[:label], e_path(node[:id]), class: css, title: node[:iri], data: { turbo_frame: "main" }
  end

  # How a sentence names a term: by a prefixed name (archi:Relationships, :Customer),
  # or, for a term without a prefix, by its IRI in angle brackets (<http://example.org/x#Customer>).
  PREFIXED_NAME = /(?<![\w\/:])(?:[A-Za-z][\w-]*)?:[A-Za-z_][\w-]*/
  BRACKETED_IRI = /<[A-Za-z][A-Za-z0-9+.-]*:[^<>\s]+>/
  TERM_IN_TEXT = /(#{BRACKETED_IRI}|#{PREFIXED_NAME})/

  # The names in a sentence that are terms here become links to them.
  def link_terms(text)
    graph = current_project.graph
    parts = text.to_s.split(TERM_IN_TEXT)
    safe_join(parts.each_with_index.map do |part, i|
      uri = (current_project.resolve(part) rescue nil) if i.odd?
      uri && graph.has_subject?(uri) ? ref(ontology_view.node(uri)) : part
    end)
  end

  # The assistant's log of one project; it stays in place while moving around that project.
  def chat_log_id
    "chat-log-#{current_project.name}"
  end

  def dot(kind)
    tag.i(class: "dot #{kind}")
  end

  def dot_for(kinds)
    kind = kinds.first.to_s
    dot(kind.include?("property") ? "property" : kind.presence || "other")
  end

  # A small drawn icon, from the path of its lines.
  def icon(path)
    tag.svg(tag.path(d: path), viewBox: "0 0 16 16", width: 14, height: 14, aria: { hidden: true })
  end

  # A value in a list, with the buttons that edit or remove it at the end of its row.
  def row_with_tools(content, *tools)
    safe_join([content, tag.span(safe_join(tools.compact), class: "row-tools")])
  end

  # Opens the dialog that edits a value.
  def edit_button(dialog_id)
    tag.button(icon("M11.3 2.6l2.1 2.1L5.2 12.9l-2.8.7.7-2.8z"), type: "button", class: "link", title: "Edit", aria: { label: "Edit" }, popovertarget: dialog_id)
  end

  # Proposes the op that removes a value; like every edit, it comes back as a diff to approve.
  def remove_button(op, summary)
    return unless op
    button_to(project_review_path(current_project), class: "link danger", title: "Remove", aria: { label: "Remove" }, params: { op: op, summary: summary }) do
      icon("M4 4l8 8M12 4l-8 8")
    end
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
