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
  #
  # Projects are parsed once and kept in memory (Project.open). Edits replace the
  # in-memory graph right away; the Turtle file is written by a background writer,
  # because serializing large vocabularies (100k triples) takes tens of seconds in pure Ruby.
  # A Marshal snapshot next to the data makes restarts fast.
  class Project
    UNDO_DEPTH = 20

    attr_reader :name, :prefixes, :path, :graph, :dir

    @cache = {}
    @cache_lock = Mutex.new
    @indexes = {}
    @index_lock = Mutex.new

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

      # The project an owl:imports IRI names: the one that declares that ontology, or uses it as its namespace.
      def find_by_iri(dir, iri)
        name = index(dir)[normalize_iri(iri)]
        name && open(dir, name)
      rescue Error
        nil
      end

      # "http://ex.org/onto#", "http://ex.org/onto/" and "http://ex.org/onto" name the same ontology.
      def normalize_iri(iri) = iri.to_s.sub(%r{[#/]+\z}, "")

      private

      # { ontology IRI => project name } for a data directory, rebuilt when a file there changes.
      def index(dir)
        files = Dir.glob(File.join(dir, "*.ttl")).sort
        stamp = files.map { |f| [f, File.mtime(f).to_r] }
        @index_lock.synchronize do
          cached = @indexes[dir]
          next cached[:map] if cached && cached[:stamp] == stamp
          map = {}
          files.each do |f|
            name = File.basename(f, ".ttl")
            ontology_iris(dir, name, f).each { |iri| map[iri] ||= name } if name.match?(NAME_PATTERN)
          end
          @indexes[dir] = { stamp: stamp, map: map }
          map
        end
      end

      # Kept in a small file next to the snapshot, so finding an import does not load every project.
      def ontology_iris(dir, name, file)
        meta = File.join(dir, ".cache", "#{name}.iris")
        mtime = File.mtime(file).to_r
        data = (Marshal.load(File.binread(meta)) rescue nil) if File.exist?(meta)
        return data[:iris] if data && data[:mtime] == mtime
        loaded = @cache_lock.synchronize { @cache.key?(file) }
        iris = open(dir, name).ontology_iris
        forget(dir, name) unless loaded
        FileUtils.mkdir_p(File.dirname(meta))
        File.binwrite(meta, Marshal.dump({ mtime: mtime, iris: iris }))
        iris
      rescue Error
        []
      end

      public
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


    # Caches a value for the current graphs: this project's and those it includes
    # (a graph object is replaced on every edit).
    def memo(key)
      stamp = [@graph, *included.map(&:graph)]
      fresh = @memo && @memo[:stamp].size == stamp.size && @memo[:stamp].zip(stamp).all? { |a, b| a.equal?(b) }
      @memo = { stamp: stamp } unless fresh
      @memo.fetch(key) { @memo[key] = yield }
    end

    # --- includes (owl:imports) ---
    # A project includes another by importing its ontology IRI. The included terms can be read and
    # referred to here; they stay in their own project and are edited there.

    # The IRI this project is imported by: its declared ontology, else its namespace.
    def ontology_iri
      declared = @graph.query({ predicate: RDF.type, object: OWL.Ontology }).map(&:subject).select(&:uri?)
      declared.find { |o| @graph.query({ subject: o, predicate: OWL.imports }).any? } || declared.first ||
        RDF::URI(Project.normalize_iri(base))
    end

    def ontology_iris
      declared = @graph.query({ predicate: RDF.type, object: OWL.Ontology }).map(&:subject).select(&:uri?)
      (declared + [base]).map { |iri| Project.normalize_iri(iri) }.uniq
    end

    def imports
      @imports = nil unless @imports_for.equal?(@graph)
      @imports_for = @graph
      @imports ||= @graph.query({ predicate: OWL.imports }).map(&:object).select(&:uri?).uniq
    end

    # The projects this one includes, directly or through another include; each once.
    def included
      refresh_includes unless @included && @included_for.equal?(@graph)
      @included
    end

    # Imports that name no project here (their terms show by name only).
    def missing_imports
      included
      @missing_imports
    end

    # Looks again at which projects the imports name. Done once per request, since other projects
    # may have been added or reloaded; an edit to this project does it by itself.
    def refresh_includes
      seen = { name => true }
      found = []
      missing = []
      queue = imports.map { |iri| [iri, true] }
      while (iri, direct = queue.shift)
        other = Project.find_by_iri(@dir, iri)
        next (missing << iri if direct) unless other
        next if seen[other.name]
        seen[other.name] = true
        found << other
        queue.concat(other.imports.map { |i| [i, false] })
      end
      @included_for = @graph
      @all_prefixes = nil
      @missing_imports = missing
      @included = found
    end

    # What a reader sees: this project's statements and those of the projects it includes.
    # Edits never go through it (see fork_graph).
    def view_graph
      others = included
      return @graph if others.empty?
      memo(:view_graph) do
        graph = fork_graph
        others.each_with_index do |other, i|
          # Blank node ids are only unique within one file.
          nodes = Hash.new { |h, n| h[n] = RDF::Node.new("inc#{i}#{n.id}") }
          graph.insert(*other.graph.statements.map do |st|
            st.to_a.any?(&:node?) ? RDF::Statement(*st.to_a.map { |t| t.node? ? nodes[t] : t }) : st
          end)
        end
        graph
      end
    end

    # Prefixes for reading and writing terms: this project's own, then those of the included projects.
    # An included project's default namespace goes by the project's name (pizza:Margherita).
    def all_prefixes
      others = included
      return @prefixes if others.empty?
      @all_prefixes ||= others.each_with_object(@prefixes.dup) do |other, all|
        other.prefixes.each do |prefix, ns|
          prefix = other.name.to_sym if prefix == :""
          all[prefix] = ns if prefix.to_s.match?(/\A[A-Za-z][\w-]*\z/) && !all.key?(prefix) && !all.value?(ns)
        end
      end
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
      used = all_prefixes.select { |k, v| k == :"" || namespaces.any? { |ns| ns.start_with?(v) } }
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
        ns = all_prefixes[m[1].to_s.to_sym]
        raise Error, "unknown prefix: #{m[1]}" unless ns
        return RDF::URI(ns + m[2])
      end
      RDF::URI(base + t.gsub(/\s+/, "_"))
    end

    def compact(uri)
      s = uri.to_s
      best = all_prefixes.select { |_, ns| s.start_with?(ns) && s.length > ns.length }.max_by { |_, ns| ns.length }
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
