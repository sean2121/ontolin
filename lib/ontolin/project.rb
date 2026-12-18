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

  # One project = one Turtle file in the data directory.
  # One project = one Turtle file in the data directory.
  #
  # Projects are parsed once and kept in memory (Project.open). Edits replace the
  # in-memory graph right away; the Turtle file is written by a background writer,
  # because serializing large vocabularies (100k triples) takes tens of seconds in pure Ruby.
  # A Marshal snapshot next to the data makes restarts fast.
  class Project
    UNDO_DEPTH = 20

    attr_reader :name, :prefixes, :path, :graph

    @cache = {}
    @cache_lock = Mutex.new

    class << self
      def list(dir)
        Dir.glob(File.join(dir, "*.ttl")).map { |f| File.basename(f, ".ttl") }.sort
      end

      def open(dir, name)
        raise Error, "invalid project name" unless name.to_s.match?(NAME_PATTERN)
        path = File.join(dir, "#{name}.ttl")
        raise Error, "project not found" unless File.exist?(path)
        @cache_lock.synchronize do
          cached = @cache[path]
          return cached if cached&.current?
          @cache[path] = new(dir, name)
        end
      end

      def create(dir, name, base: nil)
        raise Error, "invalid project name" unless name.to_s.match?(NAME_PATTERN)
        path = File.join(dir, "#{name}.ttl")
        raise Error, "project already exists" if File.exist?(path)
        File.write(path, "@prefix : <#{base || "http://example.org/#{name}#"}> .\n")
        open(dir, name)
      end

      def forget(dir, name)
        @cache_lock.synchronize { @cache.delete(File.join(dir, "#{name}.ttl")) }
      end
    end

    def initialize(dir, name)
      @dir = dir
      @name = name
      @path = File.join(dir, "#{name}.ttl")
      @undo = []
      @version = 0
      @written = 0
      @write_lock = Mutex.new
      load_file
    end

    # True while the in-memory graph matches (or is ahead of) the file on disk.
    def current?
      dirty? || @mtime == File.mtime(@path)
    end

    def dirty?
      @written < @version
    end

    # Projects are addressed by name in URLs.
    def to_param = name

    def base
      @prefixes[:""] || @inferred_base || "http://example.org/#{@name}#"
    end

    def snapshot_path
      File.join(@dir, ".cache", "#{@name}.bin")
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

    def parse(text)
      graph = RDF::Repository.new
      prefixes = {}
      RDF::Turtle::Reader.new(text, validate: true) do |reader|
        reader.each_statement { |st| graph << st }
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


    # Caches a value for the current graph (the graph object is replaced on every edit).
    def memo(key)
      @memo = { graph: @graph } unless @memo && @memo[:graph].equal?(@graph)
      @memo.fetch(key) { @memo[key] = yield }
    end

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
      used = @prefixes.select { |k, v| k == :"" || namespaces.any? { |ns| ns.start_with?(v) } }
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
      File.join(@dir, ".history", @name)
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

    # "Customer", ":Customer", "skos:Concept", "<http://...>", "http://..." -> RDF::URI
    def resolve(token)
      return nil if token.nil?
      t = token.to_s.strip
      return nil if t.empty?
      t = t[1..-2] if t.start_with?("<") && t.end_with?(">")
      return RDF::URI(t) if t.match?(%r{\A[a-z][a-z0-9+.-]*:(//|[^/\s]+:)}i) || t.start_with?("urn:")
      if (m = t.match(/\A([A-Za-z][\w-]*)?:(.*)\z/))
        ns = @prefixes[m[1].to_s.to_sym]
        raise Error, "unknown prefix: #{m[1]}" unless ns
        return RDF::URI(ns + m[2])
      end
      RDF::URI(base + t.gsub(/\s+/, "_"))
    end

    def compact(uri)
      s = uri.to_s
      best = @prefixes.select { |_, ns| s.start_with?(ns) && s.length > ns.length }.max_by { |_, ns| ns.length }
      best ? "#{best[0]}:#{s[best[1].length..]}" : "<#{s}>"
    end

    def defined?(uri)
      @graph.has_subject?(uri)
    end

    def local?(uri)
      uri.to_s.start_with?(base)
    end
  end
end
