require "rdf"
require "rdf/turtle"
require "fileutils"
require "set"

module Ontolin
  class Error < StandardError; end

  SKOS = RDF::Vocabulary.new("http://www.w3.org/2004/02/skos/core#")
  OWL = RDF::OWL
  RDFS = RDF::RDFS
  XSD = RDF::XSD

  STANDARD_PREFIXES = {
    rdf: "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
    rdfs: "http://www.w3.org/2000/01/rdf-schema#",
    owl: "http://www.w3.org/2002/07/owl#",
    xsd: "http://www.w3.org/2001/XMLSchema#",
    skos: "http://www.w3.org/2004/02/skos/core#",
    dcterms: "http://purl.org/dc/terms/"
  }.freeze

  NAME_PATTERN = /\A[A-Za-z0-9_-]{1,64}\z/

  # One ontology = one Turtle file of a project (see Project).
  #
  # Ontologies are parsed once and kept in memory (Ontology.open). Edits replace the
  # in-memory graph right away; the Turtle file is written by a background writer,
  # because serializing large vocabularies (100k triples) takes tens of seconds in pure Ruby.
  # A Marshal snapshot in the project's state directory makes restarts fast.
  class Ontology
    UNDO_DEPTH = 20

    # location: the file's path inside its project ("BPMN/BPMN.ttl"); name: its file name in lower case ("bpmn").
    attr_reader :name, :prefixes, :path, :graph, :location
    # Prefixes of the other ontologies of the project, for writing references to their terms.
    attr_accessor :shared_prefixes

    @cache = {}
    @cache_lock = Mutex.new

    class << self
      def open(path, state_dir, root = File.dirname(path))
        @cache_lock.synchronize do
          cached = @cache[path]
          return cached if cached&.current?
          @cache[path] = new(path, state_dir, root)
        end
      end

      def forget(path)
        @cache_lock.synchronize { @cache.delete(path) }
      end

      # "http://ex.org/onto#", "http://ex.org/onto/" and "http://ex.org/onto" name the same ontology.
      def normalize_iri(iri) = iri.to_s.sub(%r{[#/]+\z}, "")
    end

    def initialize(path, state_dir, root = File.dirname(path))
      @path = path
      @name = File.basename(path, ".ttl").downcase.gsub(/[^a-z0-9_-]+/, "-")
      @location = path.delete_prefix("#{root}/")
      @state_dir = state_dir
      @shared_prefixes = {}
      @undo = []
      @version = 0
      @written = 0
      @write_lock = Mutex.new
      load_file
    end

    # Borrowed from elsewhere: anything under a vendor/ folder stays as it is.
    def readonly? = "/#{@location}".include?("/vendor/")

    # Name for this file's snapshot and earlier versions.
    def state_key = @location.delete_suffix(".ttl").gsub(/[^A-Za-z0-9_-]+/, "__")

    # True while the in-memory graph matches (or is ahead of) the file on disk.
    def current?
      dirty? || (File.exist?(@path) && @mtime == File.mtime(@path))
    end

    def dirty?
      @written < @version
    end

    def base
      @prefixes[:""] || @inferred_base || "http://example.org/#{@name}#"
    end

    def snapshot_path
      File.join(@state_dir, "cache", "#{state_key}.bin")
    end

    def load_file
      @mtime = File.mtime(@path)
      data = (Marshal.load(File.binread(snapshot_path)) rescue nil) if File.exist?(snapshot_path)
      if data && data[:mtime] == @mtime.to_r
        @graph = RDF::Repository.new.insert(*data[:statements].map { |t| RDF::Statement(*t) })
        @prefixes = data[:prefixes]
      else
        @graph, prefixes = parse(File.read(@path))
        @prefixes = STANDARD_PREFIXES.merge(prefixes)
        write_snapshot
      end
      infer_base
    end

    # Blank node ids are only unique within one file; they get the ontology's name, so that the
    # ontologies of a project can be read as one graph and a statement still tells where it is from.
    def parse(text)
      graph = RDF::Repository.new
      prefixes = {}
      nodes = Hash.new { |h, n| h[n] = RDF::Node.new("#{@name.tr('-', '_')}_#{n.id}") }
      RDF::Turtle::Reader.new(text, validate: true) do |reader|
        reader.each_statement do |st|
          graph << (st.to_a.any?(&:node?) ? RDF::Statement(*st.to_a.map { |t| t.node? ? nodes[t] : t }) : st)
        end
        reader.prefixes.each { |k, v| prefixes[k.to_s.to_sym] = v.to_s }
      end
      [graph, prefixes]
    rescue RDF::ReaderError => e
      raise Error, "invalid Turtle: #{e.message}"
    end
    # Files without a ":" prefix: the project namespace is the most common namespace among subjects.
    def infer_base
      counts = Hash.new(0)
      @graph.each_subject { |s| counts[s.to_s[/\A.*[#\/]/]] += 1 if s.uri? }
      @inferred_base = counts.max_by { |_, n| n }&.first
    end


    # The IRI this ontology is imported by: the one it declares, else its namespace.
    def ontology_iri
      declared = @graph.query({ predicate: RDF.type, object: OWL.Ontology }).map(&:subject).select(&:uri?)
      declared.find { |o| @graph.query({ subject: o, predicate: OWL.imports }).any? } || declared.first ||
        RDF::URI(Ontology.normalize_iri(base))
    end

    def ontology_iris
      declared = @graph.query({ predicate: RDF.type, object: OWL.Ontology }).map(&:subject).select(&:uri?)
      (declared + [base]).map { |iri| Ontology.normalize_iri(iri) }.uniq
    end

    def imports
      @graph.query({ predicate: OWL.imports }).map(&:object).select(&:uri?).uniq
    end

    def empty? = @graph.empty?

    # Mutable copy of the current graph. O(1): RDF::Repository shares structure and copies on write.
    def fork_graph
      RDF::Repository.new(data: @graph.send(:data))
    end

    def import_turtle(text)
      graph, prefixes = parse(text)
      @prefixes = STANDARD_PREFIXES.merge(prefixes)
      replace_graph(graph)
    end

    # The graph is never mutated in place: edits build a new graph and swap it in.
    def replace_graph(graph)
      @undo.push([@graph, @prefixes])
      @undo.shift while @undo.size > UNDO_DEPTH
      @graph = graph
      infer_base
      schedule_write
    end

    def undo
      if @undo.empty?
        restore_from_history
      else
        @graph, @prefixes = @undo.pop
        infer_base
        schedule_write(history: false)
      end
    end

    def to_turtle(graph = @graph)
      namespaces = Set.new
      graph.each_term { |t| namespaces << t.to_s[/\A.*[#\/]/] if t.uri? }
      used = @shared_prefixes.reject { |k, v| @prefixes.value?(v) || k == :"" }.merge(@prefixes).select { |k, v| k == :"" || namespaces.any? { |ns| ns.start_with?(v) } }
      RDF::Turtle::Writer.buffer(prefixes: used) { |w| graph.each_statement { |st| w << st } }
    end

    # Blocks until every scheduled write has reached the disk.
    def flush
      sleep 0.05 while dirty?
    end

    private

    def schedule_write(history: true)
      @version += 1
      version = @version
      graph = @graph
      Thread.new do
        @write_lock.synchronize do
          next if version < @version # a newer edit will write
          keep_history if history
          tmp = "#{@path}.tmp"
          write_turtle(tmp, graph)
          File.rename(tmp, @path)
          @mtime = File.mtime(@path)
          write_snapshot(graph)
          @written = version
        end
      rescue StandardError => e
        warn "[ontolin] writing #{@path} failed: #{e.class}: #{e.message}"
        @written = [@written, version].max # the edit stays in memory; do not leave flush waiting forever
      end
    end

    # Serializing Turtle is slow, CPU-bound Ruby (seconds even for a small ontology). In a thread it
    # stalls every request of the server until it is done, so it runs in a child process.
    def write_turtle(path, graph)
      return File.write(path, to_turtle(graph)) unless Process.respond_to?(:fork)
      pid = fork do
        File.write(path, to_turtle(graph))
        exit!(0)
      rescue Exception # rubocop:disable Lint/RescueException -- the child must never return into the server
        exit!(1)
      end
      _, status = Process.wait2(pid)
      raise "writer process failed" unless status.success?
    end

    def write_snapshot(graph = @graph)
      FileUtils.mkdir_p(File.dirname(snapshot_path))
      data = { mtime: @mtime.to_r, prefixes: @prefixes, statements: graph.statements.map(&:to_a) }
      File.binwrite("#{snapshot_path}.tmp", Marshal.dump(data))
      File.rename("#{snapshot_path}.tmp", snapshot_path)
    end

    def history_dir
      File.join(@state_dir, "history", state_key)
    end

    def keep_history
      FileUtils.mkdir_p(history_dir)
      FileUtils.cp(@path, File.join(history_dir, "#{Time.now.utc.strftime('%Y%m%dT%H%M%S%6N')}.ttl"))
    end

    # After a restart the in-memory undo stack is empty: fall back to the saved file versions.
    def restore_from_history
      flush
      history = Dir.glob(File.join(history_dir, "*.ttl")).sort
      raise Error, "nothing to undo" if history.empty?
      FileUtils.mv(history.last, @path)
      @graph, prefixes = parse(File.read(@path))
      @prefixes = STANDARD_PREFIXES.merge(prefixes)
      @mtime = File.mtime(@path)
      write_snapshot
      infer_base
    end

    public

    # Name of the newest saved earlier version (a timestamp), for undoing after a restart.
    def last_history
      Dir.glob(File.join(history_dir, "*.ttl")).max&.then { |f| File.basename(f) }
    end

    def local?(uri)
      uri.to_s.start_with?(base)
    end
  end
end
