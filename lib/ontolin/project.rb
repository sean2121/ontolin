require "cgi"
require "delegate"
require "zip"

module Ontolin
  # One project = one folder in the data directory, holding the ontologies that are worked on together.
  # Every Turtle file in it, at any depth, is one ontology; a cloned repository is a project as it is,
  # and its files are read and written where they are:
  #
  #   archimeo/
  #     ArchiMEO.ttl
  #     BPMN/BPMN.ttl
  #     EO/EO.ttl
  #
  # What Ontolin adds follows one layout:
  #
  #     ontologies/<last part of the ontology IRI>.ttl   new and added ontologies
  #     vendor/...                                       borrowed from elsewhere, read-only
  #     catalog-v001.xml                                 ontology IRI -> file, for Protégé and ROBOT
  #     .ontolin/                                        earlier versions
  #
  # owl:imports is resolved inside the project only, by ontology IRI, wherever the file is.
  # A project is read as one graph; an edit is written to the file of the ontology the term belongs to.
  # New terms without a prefix go to the main ontology: the one named like the project, else the first.
  class Project
    FOLDERS = %w[ontologies vendor].freeze

    attr_reader :name, :dir, :root, :ontologies

    @cache = {}
    @cache_lock = Mutex.new

    class << self
      def list(dir)
        migrate(dir)
        Dir.children(dir).select { |n| n.match?(NAME_PATTERN) && files(File.join(dir, n)).any? }.sort
      end

      def open(dir, name)
        raise Error, "invalid project name" unless name.to_s.match?(NAME_PATTERN)
        migrate(dir)
        root = File.join(dir, name)
        raise Error, "project not found" unless File.directory?(root)
        @cache_lock.synchronize { @cache[root] ||= new(dir, name) }.tap(&:refresh)
      end

      def create(dir, name, base: nil)
        raise Error, "invalid project name" unless name.to_s.match?(NAME_PATTERN)
        root = File.join(dir, name)
        raise Error, "project already exists" if File.exist?(root)
        FileUtils.mkdir_p(File.join(root, "ontologies"))
        File.write(File.join(root, "ontologies", "#{name}.ttl"), "@prefix : <#{base || "http://example.org/#{name}#"}> .\n")
        open(dir, name)
      end

      # The Turtle files of a project folder, at any depth (dot folders such as .ontolin and .git are skipped).
      def files(root)
        Dir.glob(File.join(root, "**", "*.ttl")).sort
      end

      # Data directories from before projects were folders: each Turtle file becomes a project of its own.
      def migrate(dir)
        Dir.glob(File.join(dir, "*.ttl")).each do |file|
          name = File.basename(file, ".ttl")
          root = File.join(dir, name)
          next if !name.match?(NAME_PATTERN) || File.exist?(root)
          FileUtils.mkdir_p(File.join(root, "ontologies"))
          FileUtils.mv(file, File.join(root, "ontologies", "#{name}.ttl"))
          old_history = File.join(dir, ".history", name)
          next unless File.directory?(old_history)
          FileUtils.mkdir_p(File.join(root, ".ontolin", "history"))
          FileUtils.mv(old_history, File.join(root, ".ontolin", "history", name))
        end
      end

      # The file name an ontology gets here: the last part of its IRI, in lower case (…/archiMEO/EO -> "eo").
      def file_name(iri)
        Ontology.normalize_iri(iri)[%r{[^/#:]+\z}].to_s.sub(/\.(ttl|owl|rdf)\z/i, "").downcase.gsub(/[^a-z0-9_-]+/, "-")[0, 64].to_s
      end
    end

    def initialize(dir, name)
      @dir = dir
      @name = name
      @root = File.join(dir, name)
      @journal = []
      @undone = []
      @ontologies = []
    end

    # Projects are addressed by name in URLs.
    def to_param
      name
    end

    def state_dir
      File.join(@root, ".ontolin")
    end

    # Looks at the files again; done once per request, since files may be added or changed outside.
    def refresh
      paths = Project.files(@root)
      if paths.none? { |f| !"/#{f.delete_prefix(@root)}".include?("/vendor/") }
        stub = File.join(@root, "ontologies", "#{@name}.ttl")
        FileUtils.mkdir_p(File.dirname(stub))
        File.write(stub, "@prefix : <http://example.org/#{@name}#> .\n")
        paths = Project.files(@root)
      end
      @broken = {}
      loaded = paths.filter_map do |f|
        Ontology.open(f, state_dir, @root, @name)
      rescue Error => e
        @broken[f] = e.message
        nil
      end
      # A name is used once in a project (it is the prefix of the ontology's terms).
      loaded = loaded.sort_by { |o| o.readonly? ? 1 : 0 }.uniq(&:name).sort_by(&:location).tap do |kept|
        (loaded - kept).each { |o| @broken[o.path] = "another file here is also named #{o.name}" }
      end
      unless loaded.size == @ontologies.size && loaded.zip(@ontologies).all? { |a, b| a.equal?(b) }
        @ontologies = loaded
        forget_graphs
      end
      # Whenever something changed: the prefixes the files are written with, and the catalog.
      memo(:housekeeping) do
        shared = prefixes
        @ontologies.each { |o| o.shared_prefixes = shared }
        write_catalog
        true
      end
    end

    # Files that could not be read: { path => message }.
    def broken
      (@broken || {}).transform_keys { |f| f.delete_prefix("#{@root}/") }
    end

    def ontology(name)
      @ontologies.find { |o| o.name == name }
    end

    def editable
      @ontologies.reject(&:readonly?)
    end

    def main
      editable.find { |o| o.name == @name.downcase } || editable.first
    end

    def base
      main.base
    end

    def dirty?
      @ontologies.any?(&:dirty?)
    end

    def flush
      @ontologies.each(&:flush)
    end

    def store
      Ontolin.store
    end

    # Caches a value for the current state of the ontologies (an edit or a reload makes a new state).
    def memo(key)
      stamp = @ontologies.map { |o| [o.object_id, o.version] }
      @memo = { stamp: stamp } unless @memo && @memo[:stamp] == stamp
      @memo.fetch(key) { @memo[key] = yield }
    end

    # What a reader sees: the statements of every ontology of the project, read as one graph.
    def graph
      memo(:graph) { Store::Graph.new(store, @ontologies.map(&:iri)) }
    end
    alias view_graph graph

    # That graph with room for planned changes on top; nothing is written through it.
    def fork_graph
      Store::Overlay.new(graph)
    end

    # A read-only SPARQL query over every ontology of the project, read as one graph; each is also a named
    # graph. The project's prefixes need not be declared. FROM and SERVICE are refused: the data is this project's.
    def sparql(text)
      raise Error, "FROM and SERVICE are not used here: a query reads this project's ontologies" if text.match?(/\b(FROM|SERVICE)\b/i)
      prologue = prefixes.map { |prefix, ns| "PREFIX #{prefix}: <#{ns}>\n" }.join
      store.sparql(@ontologies.map(&:iri), prologue + text)
    end

    # Prefixes for reading and writing terms: the main ontology's own, then those of the others.
    # Another ontology's default namespace goes by its file name (eo:EnterpriseObject).
    def prefixes
      memo(:prefixes) do
        ([main] + (@ontologies - [main])).each_with_object({}) do |o, all|
          o.prefixes.each do |prefix, ns|
            prefix = o.name.to_sym if prefix == :"" && !o.equal?(main)
            ok = prefix == :"" || prefix.to_s.match?(/\A[A-Za-z][\w-]*\z/)
            all[prefix] = ns if ok && !all.key?(prefix) && (!all.value?(ns) || o.equal?(main))
          end
        end
      end
    end
    alias all_prefixes prefixes

    # Imports that name no ontology of this project (their terms show by name only).
    def missing_imports
      known = @ontologies.flat_map(&:ontology_iris)
      @ontologies.flat_map(&:imports).uniq.reject { |iri| known.include?(Ontology.normalize_iri(iri)) }
    end

    # The ontology a term belongs to: the one whose namespace it is in, else the one that describes it.
    def owner_of(term)
      owners = memo(:owners) { {} }
      owners.fetch(term) do |t|
        by_namespace = @ontologies.select { |o| o.local?(t) }.max_by { |o| o.base.length } if t.uri?
        described = ([main] + @ontologies).find { |o| o.graph.has_subject?(t) } unless by_namespace
        owners[t] = by_namespace || described
      end
    end

    # In the namespace of one of this project's ontologies.
    def local?(uri)
      @ontologies.any? { |o| o.local?(uri) }
    end

    def defined?(uri)
      graph.has_subject?(uri)
    end

    # The project while working in one of its ontologies: new terms written without a prefix go there.
    def scoped(ontology)
      ontology && !ontology.readonly? ? Scoped.new(self, ontology) : self
    end

    class Scoped < SimpleDelegator
      def initialize(project, ontology)
        super(project)
        @ontology = ontology
      end

      def main
        @ontology
      end

      def resolve(token)
        t = token.to_s.strip
        bare = !t.empty? && !t.start_with?("<") && !t.include?(":")
        bare ? RDF::URI(@ontology.base + t.gsub(/\s+/, "_")) : __getobj__.resolve(token)
      end
    end

    # --- edits ---

    # Why a planned change cannot be written, or nil. Statements of vendor/ ontologies and
    # statements about their terms' own namespace stay as they were borrowed.
    def refusal(add, remove)
      remove.each do |st|
        holders = @ontologies.select { |o| o.graph.has_statement?(st) }
        if holders.any? && holders.all?(&:readonly?)
          return "#{compact_term(st.subject)} is in #{holders.first.location}, which is read-only"
        end
      end
      add.each do |st|
        home = owner_of(st.subject)
        return "#{compact_term(st.subject)} belongs to #{home.location}, which is read-only" if home&.readonly?
      end
      nil
    end

    # Writes planned changes ([[add, remove], ...], in order) to the ontologies they belong to:
    # a removed statement leaves every ontology that has it, an added one goes to its subject's ontology.
    def commit(changes)
      deltas = Hash.new { |h, o| h[o] = { add: [], remove: [] } }
      has = lambda do |o, st|
        d = deltas.fetch(o, nil)
        next true if d && d[:add].include?(st)
        next false if d && d[:remove].include?(st)
        o.graph.has_statement?(st)
      end
      describes = ->(o, s) { deltas.fetch(o, nil)&.dig(:add)&.any? { |st| st.subject == s } || o.graph.has_subject?(s) }
      changes.each do |add, remove|
        remove.each do |st|
          editable.each do |o|
            next unless has.call(o, st)
            deltas[o][:add].delete(st) || deltas[o][:remove] << st
          end
        end
        add.each do |st|
          home = home_of(st, add, describes)
          next if has.call(home, st)
          deltas[home][:remove].delete(st) || deltas[home][:add] << st
        end
      end
      deltas.reject! { |_, d| d[:add].empty? && d[:remove].empty? }
      return if deltas.empty?
      deltas.each { |o, d| o.change(d[:add], d[:remove]) }
      record(deltas.map { |o, d| [:change, o.name, d[:add], d[:remove]] })
    end

    # The ontologies a planned change would be written to: where its new statements go, and where the removed ones are.
    def files_for(add, remove)
      describes = ->(o, s) { o.graph.has_subject?(s) }
      homes = add.map { |st| home_of(st, add, describes) }
      homes += remove.flat_map { |st| editable.select { |o| o.graph.has_statement?(st) } }
      homes.uniq
    end

    # Takes back the last edit, in every ontology it touched. After a restart: the newest saved file.
    def undo
      steps = @journal.pop
      remember_undone(steps)
      if steps
        steps.each do |kind, name, add, remove|
          o = ontology(name) or next
          kind == :file ? o.restore_history : o.change(remove, add, history: false)
        end
      else
        latest = editable.select(&:last_history).max_by(&:last_history)
        raise Error, "nothing to undo" unless latest
        latest.restore_history
      end
    end

    # Makes the edit that Undo took back last again. A new edit ends what can be redone.
    def redo
      steps = @undone.pop or raise Error, "nothing to redo"
      steps.each do |_kind, name, add, remove|
        o = ontology(name) or next
        o.change(add, remove)
      end
      keep_in_journal(steps)
    end

    # Adds a Turtle file to the project, or replaces the ontology of that name. The file is named after
    # the ontology's IRI unless a name is given. Returns the ontology.
    def import_turtle(text, folder: "ontologies", name: nil)
      raise Error, "an ontology goes in ontologies/ or vendor/" unless FOLDERS.include?(folder)
      probe = File.join(state_dir, "import-#{Process.pid}-#{rand(1 << 32)}.ttl")
      FileUtils.mkdir_p(state_dir)
      File.write(probe, text)
      begin
        parsed = Ontology.new(probe, state_dir, @root, @name) # also checks that the text is valid Turtle
        named_after = Project.file_name(parsed.ontology_iri)
      ensure
        FileUtils.rm_rf(probe)
        store.drop(Ontology.graph_iri(@name, probe.delete_prefix("#{@root}/")))
      end
      name = name.to_s.strip.empty? ? named_after : name.to_s.strip
      name = @name unless name.match?(NAME_PATTERN)
      existing = ontology(name)
      if existing && existing.readonly? == (folder == "vendor")
        existing.import_turtle(text) # replaced where it is
        record([[:file, existing.name]]) unless existing.readonly?
      else
        raise Error, "#{name} is already in #{existing.location}" if existing
        stub = main if folder == "ontologies" && editable.size == 1 && main.empty? # the empty file a new project starts with
        FileUtils.mkdir_p(File.join(@root, folder))
        File.write(File.join(@root, folder, "#{name}.ttl"), text)
        if stub
          stub.flush
          File.delete(stub.path)
          Ontology.forget(stub.path)
        end
      end
      refresh
      ontology(name)
    end

    # Starts an empty ontology in ontologies/: a file of its own with a namespace of its own, for terms that are
    # kept apart from the others (the classes of a model, beside the concepts of a vocabulary). Returns it.
    # Its terms are written with its name as the prefix (model:Customer).
    def add_ontology(name, base: nil)
      name = name.to_s.strip
      raise Error, "an ontology's name is made of letters, digits, - and _" unless name.match?(NAME_PATTERN)
      raise Error, "#{name} is already in #{ontology(name).location}" if ontology(name)
      base = base.to_s.strip
      base = "#{main.base.sub(/[#\/]\z/, '')}/#{name}#" if base.empty?
      raise Error, "a namespace IRI ends with # or /" unless base.match?(%r{\A[a-z][a-z0-9+.-]*:\S+[#/]\z}i)
      raise Error, "#{base} is the namespace of another ontology here" if @ontologies.any? { |o| o.base == base }
      FileUtils.mkdir_p(File.join(@root, "ontologies"))
      File.write(File.join(@root, "ontologies", "#{name}.ttl"), "@prefix : <#{base}> .\n")
      refresh
      gather_terms_of(ontology(name))
      ontology(name)
    end

    # The project as a zip archive, as its folder is laid out: every ontology in its place, and the catalog.
    # Unpacked, it opens here, in Protégé and in ROBOT as the same project.
    def to_zip
      buffer = Zip::OutputStream.write_buffer do |zip|
        @ontologies.each do |o|
          zip.put_next_entry(o.location)
          zip.write(o.to_turtle)
        end
        catalog = File.join(@root, "catalog-v001.xml")
        if File.exist?(catalog)
          zip.put_next_entry("catalog-v001.xml")
          zip.write(File.read(catalog))
        end
      end
      buffer.string
    end

    def to_turtle(name = nil)
      o = name ? ontology(name) : main
      raise Error, "no ontology named #{name}" unless o
      o.to_turtle
    end

    # --- names ---

    # "Customer", ":Customer", "skos:Concept", "<http://...>", "http://..." -> RDF::URI
    def resolve(token)
      return nil if token.nil?
      t = token.to_s.strip
      return nil if t.empty?
      t = t[1..-2] if t.start_with?("<") && t.end_with?(">")
      return RDF::URI(t) if t.match?(%r{\A[a-z][a-z0-9+.-]*:(//|[^/\s]+:)}i) || t.start_with?("urn:")
      if (m = t.match(/\A([A-Za-z][\w-]*)?:(.*)\z/))
        ns = prefixes[m[1].to_s.to_sym]
        raise Error, "unknown prefix: #{m[1]} (the prefixes here are #{prefixes.keys.reject { |key| key.to_s.empty? }.join(', ')}; a new ontology named #{m[1]} would add it)" unless ns
        return RDF::URI(ns + m[2])
      end
      RDF::URI(base + t.gsub(/\s+/, "_"))
    end

    def compact(uri)
      s = uri.to_s
      best = prefixes.select { |_, ns| s.start_with?(ns) && s.length > ns.length }.max_by { |_, ns| ns.length }
      best ? "#{best[0]}:#{s[best[1].length..]}" : "<#{s}>"
    end

    private

    # The named term a new blank node belongs with: the one it hangs from (a class and its restriction),
    # or, when nothing points at it (owl:AllDisjointClasses), the first named term it leads to.
    def anchor_of(node, statements)
      above = node
      20.times do
        holder = statements.find { |st| st.object == above }
        break unless holder
        above = holder.subject
        return above if above.uri?
      end
      below = [node]
      20.times do
        objects = statements.select { |st| below.include?(st.subject) && st.predicate != RDF.type }.map(&:object)
        named = objects.find(&:uri?)
        return named if named
        below = objects.select(&:node?)
      end
      node
    end

    # The ontology a new statement is written to: the one its subject belongs to by its namespace
    # (a blank node goes with the term it hangs from); for a borrowed or unknown term, an editable
    # ontology that describes it already, else the main one. describes: ->(ontology, subject).
    def home_of(statement, added, describes)
      home = owner_of(statement.subject)
      home = owner_of(anchor_of(statement.subject, added)) if home.nil? && statement.subject.node?
      home = editable.find { |o| describes.call(o, statement.subject) } || main if home.nil? || home.readonly?
      home
    end

    # Terms that were given names in an ontology's namespace before it had a file are in other files:
    # they move to it, with the class expressions that hang from them. One edit, which Undo takes back.
    def gather_terms_of(ontology)
      elsewhere = editable.reject { |o| o.equal?(ontology) }
      own = elsewhere.flat_map { |o| o.graph.statements.select { |st| st.subject.uri? && ontology.local?(st.subject) } }
      below = own.flat_map { |st| ClassExpression.statements_below(graph, st.object) }
      moved = (own + below).uniq
      commit([[moved, moved]]) if moved.any?
    end

    def record(steps)
      @undone.clear
      keep_in_journal(steps)
    end

    def keep_in_journal(steps)
      @journal << steps
      @journal.shift while @journal.size > Ontology::UNDO_DEPTH
    end

    # An undone edit can be made again when it is known as statements; a file put back as a whole
    # (an import, an undo after a restart) cannot.
    def remember_undone(steps)
      if steps&.all? { |kind, *| kind == :change }
        @undone << steps
      else
        @undone.clear
      end
    end

    # Graphs of files that are no longer here leave the store.
    def forget_graphs
      mine = "#{Store::GRAPHS}#{@name}/"
      (store.graphs(mine) - @ontologies.map { |o| o.iri.to_s }).each { |g| store.drop(g) }
    end

    def compact_term(t)
      t.uri? ? compact(t) : t.to_s
    end

    # catalog-v001.xml (OASIS XML Catalog, as Protégé and ROBOT read it): where each ontology IRI is here.
    def write_catalog
      entries = @ontologies.map do |o|
        %(    <uri name="#{CGI.escapeHTML(o.ontology_iri.to_s)}" uri="#{CGI.escapeHTML(o.location)}"/>)
      end
      xml = <<~XML
        <?xml version="1.0" encoding="UTF-8" standalone="no"?>
        <catalog prefer="public" xmlns="urn:oasis:names:tc:entity:xmlns:xml:catalog">
        #{entries.join("\n")}
        </catalog>
      XML
      path = File.join(@root, "catalog-v001.xml")
      File.write(path, xml) unless File.exist?(path) && File.read(path) == xml
    rescue SystemCallError => e
      warn "[ontolin] writing #{path} failed: #{e.message}"
    end
  end
end
