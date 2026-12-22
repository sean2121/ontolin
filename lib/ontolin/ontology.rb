require "rdf"
require "rdf/turtle"
require "fileutils"
require "set"

module Ontolin
  class Error < StandardError; end

  SKOS = RDF::Vocabulary.new("http://www.w3.org/2004/02/skos/core#")
  SH = RDF::Vocabulary.new("http://www.w3.org/ns/shacl#")
  OWL = RDF::OWL
  RDFS = RDF::RDFS
  XSD = RDF::XSD

  STANDARD_PREFIXES = {
    rdf: "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
    rdfs: "http://www.w3.org/2000/01/rdf-schema#",
    owl: "http://www.w3.org/2002/07/owl#",
    xsd: "http://www.w3.org/2001/XMLSchema#",
    skos: "http://www.w3.org/2004/02/skos/core#",
    sh: "http://www.w3.org/ns/shacl#",
    dcterms: "http://purl.org/dc/terms/"
  }.freeze

  NAME_PATTERN = /\A[A-Za-z0-9_-]{1,64}\z/

  # One ontology = one Turtle file of a project (see Project), held as one named graph of the store.
  #
  # The store is what is read and edited: an edit is one small update there, visible at once.
  # The Turtle file follows: a background writer rewrites it after an edit (serializing a large
  # vocabulary takes tens of seconds in pure Ruby), and a file changed outside is loaded again.
  class Ontology
    UNDO_DEPTH = 20

    # location: the file's path inside its project ("BPMN/BPMN.ttl"); name: its file name in lower case ("bpmn");
    # iri: the named graph it is in; version: counts the edits, for caches.
    attr_reader :name, :prefixes, :path, :location, :iri, :version
    # Prefixes of the other ontologies of the project, for writing references to their terms.
    attr_accessor :shared_prefixes

    @cache = {}
    @cache_lock = Mutex.new

    class << self
      def open(path, state_dir, root = File.dirname(path), project = File.basename(root))
        @cache_lock.synchronize do
          cached = @cache[path]
          return cached if cached&.current?
          @cache[path] = cached ? cached.tap(&:sync) : new(path, state_dir, root, project)
        end
      end

      def forget(path)
        @cache_lock.synchronize { @cache.delete(path) }
      end

      # "http://ex.org/onto#", "http://ex.org/onto/" and "http://ex.org/onto" name the same ontology.
      def normalize_iri(iri)
        iri.to_s.sub(%r{[#/]+\z}, "")
      end

      def graph_iri(project, location)
        RDF::URI("#{Store::GRAPHS}#{project}/#{location.gsub(/[^A-Za-z0-9._~\/-]/) { |c| c.bytes.map { |b| format('%%%02X', b) }.join }}")
      end
    end

    def initialize(path, state_dir, root = File.dirname(path), project = File.basename(root))
      @path = path
      @name = File.basename(path, ".ttl").downcase.gsub(/[^a-z0-9_-]+/, "-")
      @location = path.delete_prefix("#{root}/")
      @iri = Ontology.graph_iri(project, @location)
      @state_dir = state_dir
      @shared_prefixes = {}
      @version = 0
      @scheduled = 0 # writes of the file asked for
      @written = 0   # and done
      @write_lock = Mutex.new
      sync
    end

    def store
      Ontolin.store
    end

    # Borrowed from elsewhere: anything under a vendor/ folder stays as it is.
    def readonly?
      "/#{@location}".include?("/vendor/")
    end

    # Name for this file's earlier versions.
    def state_key
      @location.delete_suffix(".ttl").gsub(/[^A-Za-z0-9_-]+/, "__")
    end

    # True while the store has what the file has (or is ahead of it, with a write on its way).
    def current?
      dirty? || (File.exist?(@path) && @mtime == File.mtime(@path))
    end

    def dirty?
      @written < @scheduled
    end

    # Loads the file into the store, unless the store already has this very file.
    def sync
      text = File.read(@path)
      @mtime = File.mtime(@path)
      @prefixes = STANDARD_PREFIXES.merge(Ontology.scan_prefixes(text))
      stamp = file_stamp
      unless store.stamp(@iri) == stamp
        store.load(@iri, text)
        store.stamp!(@iri, stamp)
      end
      changed
    end

    # "@prefix eo: <http://...> ." and "PREFIX eo: <http://...>" declarations of a Turtle text
    # (at the start of a line, or after another statement on the same line).
    def self.scan_prefixes(text)
      text.scan(/(?:^|\.)[ \t]*(?:@prefix|PREFIX)[ \t]+([A-Za-z][\w.-]*)?:[ \t]*<([^>\s]*)>/i).to_h { |prefix, ns| [prefix.to_s.to_sym, ns] }
    end

    def base
      @prefixes[:""] || (@inferred_base ||= store.common_namespace(@iri)) || "http://example.org/#{@name}#"
    end

    # This ontology's statements, as View and Ops read them. A new object after every edit.
    def graph
      (@graph ||= Store::Graph.new(store, [@iri]))
    end

    # The IRI this ontology is imported by: the one it declares, else its namespace.
    def ontology_iri
      declared = graph.query({ predicate: RDF.type, object: OWL.Ontology }).map(&:subject).select(&:uri?)
      declared.find { |o| graph.query({ subject: o, predicate: OWL.imports }).any? } || declared.first ||
        RDF::URI(Ontology.normalize_iri(base))
    end

    def ontology_iris
      declared = graph.query({ predicate: RDF.type, object: OWL.Ontology }).map(&:subject).select(&:uri?)
      (declared + [base]).map { |iri| Ontology.normalize_iri(iri) }.uniq
    end

    def imports
      graph.query({ predicate: OWL.imports }).map(&:object).select(&:uri?).uniq
    end

    def empty?
      graph.empty?
    end

    # An edit: statements to add and to remove. The file as it was is kept for undo, unless this
    # is itself an undo (history: false).
    def change(add, remove, history: true)
      store.update(@iri, add, remove)
      changed
      schedule_write(history: history)
    end

    # Replaces the whole ontology by a Turtle text; the file as it was is kept for undo.
    def import_turtle(text)
      store.load(@iri, text) # raises on invalid Turtle, before anything is replaced
      flush_writes
      keep_history
      File.write(@path, text)
      adopt_file(text)
    end

    # Name of the newest saved earlier version (a timestamp), for undoing after a restart.
    def last_history
      Dir.glob(File.join(history_dir, "*.ttl")).max&.then { |f| File.basename(f) }
    end

    # Puts the newest saved earlier version back.
    def restore_history
      flush_writes
      history = Dir.glob(File.join(history_dir, "*.ttl")).sort
      raise Error, "nothing to undo" if history.empty?
      text = File.read(history.last)
      store.load(@iri, text)
      FileUtils.mv(history.last, @path)
      adopt_file(text)
    end

    def to_turtle
      # One table of blank nodes for the whole read: without it every mention of a blank node is a node
      # of its own, and the file loses its restrictions and lists.
      statements = store.query([@iri], nil, nil, nil, {}).map { |statement| as_owl_writes(statement) }
      # The writer leaves the prefixes out of a file without statements; an empty ontology keeps its namespace.
      return "@prefix : <#{base}> .\n" if statements.empty?
      graph = RDF::Repository.new.insert(*statements)
      namespaces = Set.new
      graph.each_term { |t| namespaces << t.to_s[/\A.*[#\/]/] if t.uri? }
      used = @shared_prefixes.reject { |k, v| @prefixes.value?(v) || k == :"" }.merge(@prefixes).select { |k, v|
        k == :"" || namespaces.any? { |ns| ns.start_with?(v) }
      }
      RDF::Turtle::Writer.buffer(prefixes: used) { |w| graph.each_statement { |st| w << st } }
    end

    # Blocks until every scheduled write has reached the disk.
    def flush
      sleep 0.05 while dirty?
    end

    def local?(uri)
      uri.to_s.start_with?(base)
    end

    private

    CARDINALITIES = %w[cardinality minCardinality maxCardinality qualifiedCardinality minQualifiedCardinality maxQualifiedCardinality]
                    .map { |name| RDF::URI("#{OWL}#{name}") }.freeze

    # Oxigraph keeps every whole number as xsd:integer; OWL 2 writes a cardinality as xsd:nonNegativeInteger.
    def as_owl_writes(statement)
      return statement unless CARDINALITIES.include?(statement.predicate) && statement.object.literal?
      number = RDF::Literal.new(statement.object.to_s, datatype: XSD.nonNegativeInteger)
      RDF::Statement(statement.subject, statement.predicate, number)
    end

    def file_stamp
      "#{File.mtime(@path).to_r}-#{File.size(@path)}"
    end

    # The store changed: what was read from it is stale.
    def changed
      @version += 1
      @graph = nil
      @inferred_base = nil
    end

    # The file now is what the store has.
    def adopt_file(text)
      @mtime = File.mtime(@path)
      @prefixes = STANDARD_PREFIXES.merge(Ontology.scan_prefixes(text))
      store.stamp!(@iri, file_stamp)
      changed
    end

    alias flush_writes flush

    def schedule_write(history: true)
      turn = (@scheduled += 1)
      Thread.new do
        @write_lock.synchronize do
          next if turn < @scheduled # a newer edit will write
          keep_history if history
          tmp = "#{@path}.tmp"
          write_turtle(tmp)
          File.rename(tmp, @path)
          @mtime = File.mtime(@path)
          store.stamp!(@iri, file_stamp)
          @written = turn
        end
      rescue StandardError => e
        warn "[ontolin] writing #{@path} failed: #{e.class}: #{e.message}"
        @written = [@written, turn].max # the edit stays in the store; do not leave flush waiting forever
      end
    end

    # Serializing Turtle is slow, CPU-bound Ruby (seconds even for a small ontology). In a thread it
    # stalls every request of the server until it is done, so it runs in a child process.
    def write_turtle(path)
      return File.write(path, to_turtle) unless Process.respond_to?(:fork)
      pid = fork do
        File.write(path, to_turtle)
        exit!(0)
      rescue Exception # rubocop:disable Lint/RescueException -- the child must never return into the server
        exit!(1)
      end
      _, status = Process.wait2(pid)
      raise "writer process failed" unless status.success?
    end

    def history_dir
      File.join(@state_dir, "history", state_key)
    end

    def keep_history
      FileUtils.mkdir_p(history_dir)
      FileUtils.cp(@path, File.join(history_dir, "#{Time.now.utc.strftime('%Y%m%dT%H%M%S%6N')}.ttl"))
    end
  end
end
