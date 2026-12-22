require "json"
require "net/http"
require "uri"
require "zlib"
require "sparql"

module Ontolin
  # Where the triples are. One ontology file is one named graph (urn:ontolin:g:<project>/<path>).
  #
  # Two stores speak the same small interface:
  #   Store::Oxigraph  an Oxigraph server (OXIGRAPH_URL): fast loading, queries answered there, a SPARQL endpoint
  #   Store::Memory    rdf.rb repositories in this process: no other service needed (tests, a quick start)
  #
  # Blank nodes are kept as IRIs (urn:ontolin:b:<id>) in Oxigraph, since SPARQL cannot name a blank node;
  # they are blank nodes again when read here and when written to Turtle.
  module Store
    GRAPHS = "urn:ontolin:g:".freeze

    def self.build
      url = ENV["OXIGRAPH_URL"].to_s.strip
      url.empty? ? Memory.new : Oxigraph.new(url)
    end

    # A short tag for a graph's blank nodes, so that they stay apart when graphs are read together.
    def self.tag(iri)
      Zlib.crc32(iri.to_s).to_s(36)
    end

    def self.match?(st, s, p, o)
      (s.nil? || st.subject == s) && (p.nil? || st.predicate == p) && (o.nil? || st.object == o)
    end

    # The answer to a query someone wrote: a table (rows of RDF terms, nil where unbound), or a yes or no.
    # The triples of a CONSTRUCT or DESCRIBE are a table of subject, predicate and object.
    Answer = Struct.new(:vars, :rows, :boolean) do
      def self.table(vars, rows)
        new(vars.map(&:to_s), rows, nil)
      end

      def self.triples(statements)
        table(%w[subject predicate object], statements.map { |st| [st.subject, st.predicate, st.object] })
      end

      def self.yes_or_no(value)
        new([], [], value)
      end

      def boolean?
        !boolean.nil?
      end
    end

    class Memory
      def initialize
        @graphs = {}
        @stamps = {}
      end

      def load(iri, turtle)
        graph = RDF::Repository.new
        tag = Store.tag(iri)
        nodes = Hash.new { |h, n| h[n] = RDF::Node.new("#{tag}x#{n.id.gsub(/[^A-Za-z0-9]/, '')}") }
        RDF::Turtle::Reader.new(turtle, validate: true) do |reader|
          reader.each_statement do |st|
            graph << (st.to_a.any?(&:node?) ? RDF::Statement(*st.to_a.map { |t| t.node? ? nodes[t] : t }) : st)
          end
        end
        @graphs[iri.to_s] = graph
      rescue RDF::ReaderError => e
        raise Error, "invalid Turtle: #{e.message}"
      end

      def drop(iri)
        @graphs.delete(iri.to_s)
        @stamps.delete(iri.to_s)
      end

      def graphs(prefix)
        @graphs.keys.select { |g| g.start_with?(prefix) }
      end

      def stamp(iri)
        @stamps[iri.to_s]
      end

      def stamp!(iri, value)
        @stamps[iri.to_s] = value
      end

      def query(iris, s = nil, p = nil, o = nil, _nodes = nil)
        pattern = { subject: s, predicate: p, object: o }.compact
        found = iris.flat_map { |g| @graphs[g.to_s]&.query(pattern).to_a }
        iris.size > 1 ? found.uniq : found
      end

      def ask(iris, s = nil, p = nil, o = nil)
        pattern = { subject: s, predicate: p, object: o }.compact
        iris.any? { |g| (repo = @graphs[g.to_s]) && !repo.query(pattern).first.nil? }
      end

      def update(iri, add, remove)
        repo = (@graphs[iri.to_s] ||= RDF::Repository.new)
        repo.delete(*remove) unless remove.empty?
        repo.insert(*add) unless add.empty?
      end

      # Subjects with a matching literal or IRI.
      def search(iris, text, limit)
        q = text.to_s.downcase
        hits = []
        iris.each do |g|
          @graphs[g.to_s]&.each_statement do |st|
            s = st.subject
            next unless s.uri? && !hits.include?(s)
            hits << s if (st.object.literal? && st.object.to_s.downcase.include?(q)) || s.to_s.downcase.include?(q)
            return hits if hits.size >= limit
          end
        end
        hits
      end

      # The namespace most subjects of a graph are in.
      def common_namespace(iri)
        counts = Hash.new(0)
        @graphs[iri.to_s]&.each_subject { |s| counts[s.to_s[/\A.*[#\/]/]] += 1 if s.uri? }
        counts.max_by { |_, n| n }&.first
      end

      # A read-only query over some graphs: their union is the default graph, and each is a named graph.
      def sparql(iris, text)
        data = RDF::Repository.new
        iris.each do |g|
          @graphs[g.to_s]&.each_statement do |st|
            data << st
            data << RDF::Statement(st.subject, st.predicate, st.object, graph_name: RDF::URI(g.to_s))
          end
        end
        answer(SPARQL.execute(text, data))
      rescue SPARQL::MalformedQuery => e
        raise Error, "SPARQL: #{e.message}"
      end

      def reset!
        @graphs.clear
        @stamps.clear
      end

      private

      def answer(result)
        case result
        when true, false then Answer.yes_or_no(result)
        when RDF::Literal::Boolean then Answer.yes_or_no(result.true?)
        when RDF::Query::Solutions
          vars = result.variable_names
          Answer.table(vars, result.map { |solution| vars.map { |v| solution[v] } })
        else Answer.triples(result.each_statement.to_a)
        end
      end
    end

    class Oxigraph
      SKOLEM = "urn:ontolin:b:".freeze
      META = "urn:ontolin:meta".freeze
      STAMP = "urn:ontolin:stamp".freeze
      BATCH = 2000 # statements per update request
      LOG_WIDTH = 600

      def initialize(url)
        @base = URI(url.chomp("/"))
      end

      def load(iri, turtle)
        store = "/store?graph=#{URI.encode_www_form_component(iri.to_s)}"
        res = http(:put, store, turtle, "Content-Type" => "text/turtle")
        raise Error, "invalid Turtle: #{res.body.to_s.strip[0, 300]}" if res.code.start_with?("4")
        check(res)
        return unless select("ASK { GRAPH #{ref(iri)} { ?s ?p ?o FILTER(isBlank(?s) || isBlank(?o)) } }")["boolean"]
        # Give the blank nodes names that queries and updates can use.
        tag = Store.tag(iri)
        triples = check(http(:get, store, nil, "Accept" => "application/n-triples")).body.force_encoding("UTF-8")
        triples = triples.gsub(/"(?:[^"\\]|\\.)*"|_:[A-Za-z0-9]+/) { |m| m.start_with?('"') ? m : "<#{SKOLEM}#{tag}x#{m[2..]}>" }
        check(http(:put, store, triples, "Content-Type" => "application/n-triples"))
      end

      def drop(iri)
        update_raw("DROP SILENT GRAPH #{ref(iri)} ; DELETE WHERE { GRAPH <#{META}> { #{ref(iri)} <#{STAMP}> ?v } }")
      end

      def graphs(prefix)
        rows("SELECT ?g WHERE { GRAPH ?g {} }").map { |r| r["g"]["value"] }.select { |g| g.start_with?(prefix) }
      end

      # What was loaded into a graph (a file's time and size), to load a file again only when it changed.
      def stamp(iri)
        rows("SELECT ?v WHERE { GRAPH <#{META}> { #{ref(iri)} <#{STAMP}> ?v } }").first&.dig("v", "value")
      end

      def stamp!(iri, value)
        update_raw("DELETE WHERE { GRAPH <#{META}> { #{ref(iri)} <#{STAMP}> ?v } } ; " \
                   "INSERT DATA { GRAPH <#{META}> { #{ref(iri)} <#{STAMP}> #{term(RDF::Literal.new(value.to_s))} } }")
      end

      # nodes: a table of the blank nodes read so far ({ id => node }). rdf.rb tells blank nodes apart by
      # object, not by id, in hashes and sets: with the table, one blank node is one object for its reader.
      def query(iris, s = nil, p = nil, o = nil, nodes = nil)
        return [] if iris.empty?
        open = { s: s, p: p, o: o }.select { |_, v| v.nil? }.keys
        return (ask(iris, s, p, o) ? [RDF::Statement(s, p, o)] : []) if open.empty?
        pattern = [s ? term(s) : "?s", p ? term(p) : "?p", o ? term(o) : "?o"].join(" ")
        found = rows("SELECT DISTINCT #{open.map { |v| "?#{v}" }.join(' ')} #{from(iris)} WHERE { #{pattern} }")
        nodes&.store(s.id, s) if s&.node? && !nodes.key?(s.id)
        nodes&.store(o.id, o) if o&.node? && !nodes.key?(o.id)
        found.map { |r| RDF::Statement(s || value(r["s"], nodes), p || value(r["p"]), o || value(r["o"], nodes)) }
      end

      def ask(iris, s = nil, p = nil, o = nil)
        return false if iris.empty?
        pattern = [s ? term(s) : "?s", p ? term(p) : "?p", o ? term(o) : "?o"].join(" ")
        select("ASK #{from(iris)} { #{pattern} }")["boolean"]
      end

      def update(iri, add, remove)
        block = ->(sts) { "{ GRAPH #{ref(iri)} { #{sts.map { |st| "#{term(st.subject)} #{term(st.predicate)} #{term(st.object)} ." }.join(' ')} } }" }
        if add.size + remove.size <= BATCH # the usual edit: one request, applied as a whole
          parts = []
          parts << "DELETE DATA #{block.call(remove)}" unless remove.empty?
          parts << "INSERT DATA #{block.call(add)}" unless add.empty?
          return parts.empty? ? nil : update_raw(parts.join(" ; "))
        end
        remove.each_slice(BATCH) { |sts| update_raw("DELETE DATA #{block.call(sts)}") }
        add.each_slice(BATCH) { |sts| update_raw("INSERT DATA #{block.call(sts)}") }
      end

      def search(iris, text, limit)
        return [] if iris.empty?
        q = term(RDF::Literal.new(text.to_s.downcase))
        rows("SELECT DISTINCT ?s #{from(iris)} WHERE { ?s ?p ?o FILTER(isIRI(?s) && !STRSTARTS(STR(?s), \"#{SKOLEM}\") && " \
             "((isLiteral(?o) && CONTAINS(LCASE(STR(?o)), #{q})) || CONTAINS(LCASE(STR(?s)), #{q}))) } LIMIT #{limit.to_i}")
          .map { |r| value(r["s"]) }
      end

      def common_namespace(iri)
        rows("SELECT ?ns (COUNT(*) AS ?n) #{from([iri])} WHERE { ?s ?p ?o FILTER(isIRI(?s) && !STRSTARTS(STR(?s), \"#{SKOLEM}\")) " \
             "BIND(REPLACE(STR(?s), \"[^#/]*$\", \"\") AS ?ns) } GROUP BY ?ns ORDER BY DESC(?n) LIMIT 1").first&.dig("ns", "value")
      end

      # Empties the whole store: only for a store that tests own.
      def reset!
        raise Error, "refusing to empty the store outside tests" unless ENV["RAILS_ENV"] == "test"
        update_raw("DROP ALL")
      end

      # A read-only query someone wrote, over some graphs only: their union is the default graph, and each
      # is a named graph. The dataset given with the request takes the place of any the query names.
      def sparql(iris, text)
        iris = ["#{GRAPHS}none"] if iris.empty? # with no dataset given, every graph of the store would be seen
        dataset = iris.flat_map { |g| [["default-graph-uri", g.to_s], ["named-graph-uri", g.to_s]] }
        res = logged(text) do
          http(:post, "/query", URI.encode_www_form([["query", text]] + dataset),
               "Content-Type" => "application/x-www-form-urlencoded", "Accept" => "application/sparql-results+json, application/n-triples")
        end
        raise Error, "SPARQL: #{res.body.to_s.strip[0, 500]}" if res.code.start_with?("4")
        body = check(res).body.force_encoding("UTF-8")
        return Answer.triples(triples(body)) if res["Content-Type"].to_s.start_with?("application/n-triples")
        json = JSON.parse(body)
        return Answer.yes_or_no(json["boolean"]) if json.key?("boolean")
        vars = json.dig("head", "vars")
        Answer.table(vars, json.dig("results", "bindings").map { |b| vars.map { |v| b[v] && value(b[v]) } })
      end

      # A read-only SPARQL query, for what the pattern interface does not cover.
      def select(sparql)
        res = logged(sparql) do
          check(http(:post, "/query", URI.encode_www_form(query: sparql),
                     "Content-Type" => "application/x-www-form-urlencoded", "Accept" => "application/sparql-results+json"))
        end
        JSON.parse(res.body)
      end

      private

      def rows(sparql)
        select(sparql).dig("results", "bindings")
      end

      def update_raw(sparql)
        logged(sparql) { check(http(:post, "/update", sparql, "Content-Type" => "application/sparql-update")) }
      end

      # SPARQL_LOG=1 prints every query and update with the time it took (a long update is cut short).
      def logged(sparql)
        return yield unless ENV["SPARQL_LOG"] == "1"
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        begin
          yield
        ensure
          ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round(1)
          text = sparql.length > LOG_WIDTH ? "#{sparql[0, LOG_WIDTH]}… (#{sparql.length} chars)" : sparql
          $stdout.puts("[sparql] #{ms}ms #{text}")
          $stdout.flush
        end
      end

      def from(iris)
        iris.map { |g| "FROM #{ref(g)}" }.join(" ")
      end

      def ref(iri)
        "<#{iri.to_s.gsub(/[<>"{}|^`\\\s]/) { |c| format('%%%02X', c.ord) }}>"
      end

      def term(t)
        return "<#{SKOLEM}#{t.id}>" if t.node?
        return ref(t) if t.uri?
        RDF::NTriples.serialize(t)
      end

      def value(v, nodes = nil)
        case v["type"]
        when "uri" then v["value"].start_with?(SKOLEM) ? node(v["value"].delete_prefix(SKOLEM), nodes) : RDF::URI(v["value"])
        when "bnode" then node(v["value"], nodes)
        else
          if v["xml:lang"] then RDF::Literal.new(v["value"], language: v["xml:lang"].to_sym)
          elsif v["datatype"] && v["datatype"] != XSD.string.to_s then RDF::Literal.new(v["value"], datatype: RDF::URI(v["datatype"]))
          else RDF::Literal.new(v["value"])
          end
        end
      end

      def node(id, nodes)
        nodes ? (nodes[id] ||= RDF::Node.new(id)) : RDF::Node.new(id)
      end

      # N-Triples from the store, with its named blank nodes as blank nodes again.
      def triples(ntriples)
        nodes = {}
        unskolem = ->(t) { t.uri? && t.to_s.start_with?(SKOLEM) ? node(t.to_s.delete_prefix(SKOLEM), nodes) : t }
        RDF::NTriples::Reader.new(ntriples).map { |st| RDF::Statement(*st.to_a.first(3).map(&unskolem)) }
      end

      def check(res)
        raise Error, "store error #{res.code}: #{res.body.to_s.strip[0, 300]}" unless res.is_a?(Net::HTTPSuccess)
        res
      end

      # One connection per thread (and per process: a forked writer opens its own), reopened once if it went stale.
      def http(verb, path, body, headers)
        req = Net::HTTP.const_get(verb.capitalize).new(path, headers)
        req.body = body if body
        attempts = 0
        begin
          key = :"ontolin_store_#{Process.pid}"
          conn = (Thread.current[key] ||= Net::HTTP.start(@base.host, @base.port, use_ssl: @base.scheme == "https", read_timeout: 300))
          conn.request(req)
        rescue IOError, EOFError, SystemCallError, Net::OpenTimeout, Net::ReadTimeout => e
          Thread.current[key] = nil
          retry if (attempts += 1) < 2
          raise Error, "the store at #{@base} cannot be reached: #{e.message}"
        end
      end
    end

    # Some graphs of the store, read as one. Answers the pattern queries of View and Ops, and keeps what it
    # fetched: everything about a subject it was asked about, and the whole of a predicate that keeps being
    # asked for (types, hierarchy, labels), so that drawing a tree does not ask once per node.
    # A view is for one state of its graphs: an edit makes a new one.
    class Graph
      MISSES = 24

      attr_reader :iris

      def initialize(store, iris)
        @store = store
        @iris = iris.map(&:to_s)
        @subjects = {}
        @predicates = {}
        @direct = {}
        @misses = Hash.new(0)
        @nodes = {}
      end

      def query(pattern = {})
        s, p, o = pattern.values_at(:subject, :predicate, :object)
        if s
          found = if @subjects.key?(s) then @subjects[s]
                  elsif p && (index = wanted(p)) then index[:s][s] || []
                  else about(s)
                  end
          found.select { |st| Store.match?(st, nil, p, o) }
        elsif p
          index = o ? wanted(p) : whole(p)
          return (o ? index[:o][o] || [] : index[:all]) if index
          @direct[[p, o]] ||= @store.query(@iris, nil, p, o, @nodes)
        elsif o
          @direct[[nil, o]] ||= @store.query(@iris, nil, nil, o, @nodes)
        else
          statements
        end
      end

      def has_subject?(s)
        !about(s).empty?
      end

      def has_statement?(st)
        !query({ subject: st.subject, predicate: st.predicate, object: st.object }.compact).empty?
      end

      def statements
        (@all ||= @store.query(@iris, nil, nil, nil, @nodes))
      end

      def each_statement(&block)
        statements.each(&block)
      end

      def subjects
        statements.map(&:subject).uniq
      end

      def count
        statements.size
      end

      def empty?
        !@store.ask(@iris)
      end

      def search(text, limit = 200)
        @store.search(@iris, text, limit)
      end

      private

      def about(s)
        @subjects[s] ||= @all ? (@by_subject ||= @all.group_by(&:subject))[s] || [] : @store.query(@iris, s, nil, nil, @nodes)
      end

      # The index of a predicate, once it is worth fetching whole; nil until then.
      def wanted(p)
        @predicates[p] || ((@misses[p] += 1) > MISSES ? whole(p) : nil)
      end

      def whole(p)
        @predicates[p] ||= begin
          all = @store.query(@iris, nil, p, nil, @nodes)
          { all: all, s: all.group_by(&:subject), o: all.group_by(&:object) }
        end
      end
    end

    # A graph with planned changes on top: later ops of a plan see the earlier ones, nothing is written.
    class Overlay
      def initialize(base)
        @base = base
        @added = []
        @removed = {}
      end

      def insert(*statements)
        statements.each do |st|
          @removed.delete(st)
          @added << st unless @added.include?(st)
        end
        self
      end

      def delete(*statements)
        statements.each do |st|
          @added.delete(st)
          @removed[st] = true
        end
        self
      end

      def query(pattern = {})
        s, p, o = pattern.values_at(:subject, :predicate, :object)
        kept = @base.query(pattern)
        kept = kept.reject { |st| @removed.key?(st) } unless @removed.empty?
        extra = @added.select { |st| Store.match?(st, s, p, o) }
        extra.empty? ? kept : (kept + extra).uniq
      end

      def has_subject?(s)
        !query({ subject: s }).empty?
      end

      def has_statement?(st)
        !query({ subject: st.subject, predicate: st.predicate, object: st.object }.compact).empty?
      end

      def statements
        query
      end

      def each_statement(&block)
        statements.each(&block)
      end

      def subjects
        statements.map(&:subject).uniq
      end

      def count
        statements.size
      end
    end
  end

  class << self
    attr_writer :store

    def store
      (@store ||= Store.build)
    end
  end
end
