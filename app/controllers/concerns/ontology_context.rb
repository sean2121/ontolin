# Access to the open project and how its terms are displayed, shared by the HTML and JSON controllers.
module OntologyContext
  extend ActiveSupport::Concern

  # Edits read the current graph and swap in a new one; one at a time.
  WRITE_LOCK = Mutex.new

  private

  def data_dir
    Rails.configuration.x.data_dir
  end

  def project_names
    Ontolin::Project.list(data_dir)
  end

  # The project named in the URL: /projects/:id, or /projects/:project_id/... for what belongs to it.
  def project_name
    params[:project_id] || (params[:id] if controller_name == "projects")
  end

  def current_project
    @current_project ||= Ontolin::Project.open(data_dir, project_name)
  end

  # Language used to pick labels: the browser's first preference.
  def ui_lang
    request.headers["Accept-Language"].to_s[/\A[A-Za-z]{2,3}/]&.downcase || "en"
  end

  # "name" shows prefixed names (as Protégé does), "label" shows labels.
  def render_mode
    "name"
  end

  # Annotation properties labels are taken from, in order; nil means the default (skos:prefLabel, rdfs:label).
  def label_props
    nil
  end

  # The language model the reader chose for plain-language edits; nil means the configured default.
  def llm_model
    nil
  end

  # The one ontology of the project being worked in; nil means all of them.
  def scope
    nil
  end

  # Where edits are planned: new terms without a prefix go to the ontology in scope.
  def edit_project
    current_project.scoped(scope)
  end

  def ontology_view
    Ontolin::View.new(current_project, lang: ui_lang, render: render_mode, label_props: label_props, scope: scope)
  end

  def outline
    current_project.memo([:outline, ui_lang, render_mode, label_props, scope&.name]) { Outline.new(ontology_view) }
  end

  # What the checks find in the project: the SKOS checks of the vocabulary, then the SHACL validation of the data.
  def checks
    [Ontolin::SkosCheck.new(current_project), Ontolin::ShaclCheck.new(current_project)]
  end

  # The terms of this project among the ids an answer names.
  def known_terms(ids)
    graph = current_project.graph
    view = ontology_view
    Array(ids).filter_map do |id|
      uri = current_project.resolve(id) rescue nil
      view.node(uri).merge(kinds: view.kinds(uri)) if uri && graph.has_subject?(uri)
    end.uniq { |n| n[:iri] }
  end

  def changes_for(ops)
    changes, = Ontolin::Ops.plan(edit_project, ops)
    Ontolin::Ops.to_json_changes(current_project, changes)
  end

  def apply_ops(ops)
    changes = WRITE_LOCK.synchronize { Ontolin::Ops.apply(edit_project, ops) }
    Ontolin::Ops.to_json_changes(current_project, changes)
  end
end
