require "cgi"
require "delegate"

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
  #     .ontolin/                                        snapshots and earlier versions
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
      def files(root) = Dir.glob(File.join(root, "**", "*.ttl")).sort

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
      @ontologies = []
    end

    # Projects are addressed by name in URLs.
    def to_param = name

    def state_dir = File.join(@root, ".ontolin")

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
        Ontology.open(f, state_dir, @root)
      rescue Error => e
        @broken[f] = e.message
        nil
      end
      # A name is used once in a project (it is the prefix of the ontology's terms).
      loaded = loaded.sort_by { |o| o.readonly? ? 1 : 0 }.uniq(&:name).sort_by(&:location).tap do |kept|
        (loaded - kept).each { |o| @broken[o.path] = "another file here is also named #{o.name}" }
      end
      return if loaded.size == @ontologies.size && loaded.zip(@ontologies).all? { |a, b| a.equal?(b) }
      @ontologies = loaded
      @prefixes = nil
      shared = prefixes
      @ontologies.each { |o| o.shared_prefixes = shared }
      write_catalog
    end

    # Files that could not be read: { path => message }.
    def broken = (@broken || {}).transform_keys { |f| f.delete_prefix("#{@root}/") }

    def ontology(name) = @ontologies.find { |o| o.name == name }

    def editable = @ontologies.reject(&:readonly?)

    def main
      editable.find { |o| o.name == @name.downcase } || editable.first
    end

    def base = main.base

    def dirty? = @ontologies.any?(&:dirty?)

    def flush = @ontologies.each(&:flush)

    # Caches a value for the current graphs (a graph object is replaced on every edit).
    def memo(key)
      stamp = @ontologies.map(&:graph)
      fresh = @memo && @memo[:stamp].size == stamp.size && @memo[:stamp].zip(stamp).all? { |a, b| a.equal?(b) }
      @memo = { stamp: stamp } unless fresh
      @memo.fetch(key) { @memo[key] = yield }
    end

    # What a reader sees: the statements of every ontology of the project.
    def graph
      return main.graph if @ontologies.size == 1
      memo(:graph) do
        @ontologies.each_with_object(RDF::Repository.new) { |o, all| all.insert(*o.graph.statements) }
      end
    end
    alias view_graph graph

    # Mutable copy of that graph, for planning edits. O(1): RDF::Repository shares structure and copies on write.
    def fork_graph
      RDF::Repository.new(data: graph.send(:data))
    end

    # Prefixes for reading and writing terms: the main ontology's own, then those of the others.
    # Another ontology's default namespace goes by its file name (eo:EnterpriseObject).
    def prefixes
      @prefixes ||= ([main] + (@ontologies - [main])).each_with_object({}) do |o, all|
        o.prefixes.each do |prefix, ns|
          prefix = o.name.to_sym if prefix == :"" && !o.equal?(main)
          ok = prefix == :"" || prefix.to_s.match?(/\A[A-Za-z][\w-]*\z/)
          all[prefix] = ns if ok && !all.key?(prefix) && (!all.value?(ns) || o.equal?(main))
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
      memo(:owners) { {} }.fetch(term) do |t|
        by_namespace = @ontologies.select { |o| o.local?(t) }.max_by { |o| o.base.length } if t.uri?
        described = ([main] + @ontologies).find { |o| o.graph.has_subject?(t) } unless by_namespace
        memo(:owners)[t] = by_namespace || described
      end
    end

    # In the namespace of one of this project's ontologies.
    def local?(uri) = @ontologies.any? { |o| o.local?(uri) }

    def defined?(uri) = graph.has_subject?(uri)

    # The project while working in one of its ontologies: new terms written without a prefix go there.
    def scoped(ontology) = ontology && !ontology.readonly? ? Scoped.new(self, ontology) : self

    class Scoped < SimpleDelegator
      def initialize(project, ontology)
        super(project)
        @ontology = ontology
      end

      def main = @ontology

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

    # Writes planned changes ([[add, remove], ...], in order) to the files they belong to:
    # a removed statement leaves every ontology that has it, an added one goes to its subject's ontology.
    def commit(changes)
      graphs = {}
      work = ->(o) { graphs[o] ||= o.fork_graph }
      changes.each do |add, remove|
        remove.each do |st|
          editable.each { |o| work.call(o).delete(st) if (graphs[o] || o.graph).has_statement?(st) }
        end
        add.each do |st|
          home = owner_of(st.subject)
          home = editable.find { |o| (graphs[o] || o.graph).has_subject?(st.subject) } || main if home.nil? || home.readonly?
          work.call(home).insert(st)
        end
      end
      return if graphs.empty?
      graphs.each { |o, g| o.replace_graph(g) }
      @journal << graphs.keys.map(&:name)
      @journal.shift while @journal.size > Ontology::UNDO_DEPTH
    end

    # Takes back the last edit, in every file it touched. After a restart: the newest saved version.
    def undo
      names = @journal.pop
      targets = names ? names.filter_map { |n| ontology(n) } : [editable.select(&:last_history).max_by(&:last_history)].compact
      raise Error, "nothing to undo" if targets.empty?
      targets.each(&:undo)
    end

    # Adds a Turtle file to the project, or replaces the ontology of that name. The file is named after
    # the ontology's IRI unless a name is given. Returns the ontology.
    def import_turtle(text, folder: "ontologies", name: nil)
      raise Error, "an ontology goes in ontologies/ or vendor/" unless FOLDERS.include?(folder)
      probe = File.join(state_dir, "import-#{Process.pid}-#{rand(1 << 32)}.ttl")
      FileUtils.mkdir_p(state_dir)
      File.write(probe, text)
      begin
        parsed = Ontology.new(probe, File.join(state_dir, "probe"))
      ensure
        FileUtils.rm_rf([probe, File.join(state_dir, "probe")])
      end
      name = name.to_s.strip.empty? ? Project.file_name(parsed.ontology_iri) : name.to_s.strip
      name = @name unless name.match?(NAME_PATTERN)
      existing = ontology(name)
      if existing && existing.readonly? == (folder == "vendor")
        existing.import_turtle(text) # replaced where it is
        @journal << [existing.name] unless existing.readonly?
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
        raise Error, "unknown prefix: #{m[1]}" unless ns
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

    def compact_term(t) = t.uri? ? compact(t) : t.to_s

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
