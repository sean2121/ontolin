module Ontolin
  # Renders OWL class expressions (the blank-node structures behind restrictions,
  # unions, intersections ...) in Manchester syntax, as Protégé's class description does.
  # Output is a list of tokens so the UI can link named terms:
  #   { kw: "some" } | { text: "(" } | { literal: "3" } | node hash
  class Manchester
    def initialize(graph, node_fn)
      @g = graph
      @node = node_fn
    end

    def render(term, nested: false, seen: [])
      return [@node.call(term)] if term.uri?
      return [{ literal: literal(term) }] if term.literal?
      return [{ text: "…" }] if seen.include?(term) # cyclic blank nodes
      seen += [term]
      tokens = expression(term, seen)
      nested && tokens.size > 1 ? [{ text: "(" }, *tokens, { text: ")" }] : tokens
    end

    # The tokens as one line of text, with terms by their ids: what a dialog offers for editing
    # and what ClassExpression::Parser reads back.
    def self.text(tokens)
      words = tokens.map { |token| token[:kw] || token[:text] || token[:literal] || token[:id] }
      words.join(" ").gsub(/([({]) /, '\\1').gsub(/ ([)},])/, '\\1')
    end

    private

    PLAIN_DATATYPES = [XSD.integer, XSD.decimal, XSD.boolean, XSD.nonNegativeInteger].freeze

    # A literal as Manchester syntax writes it: 42, "text", "text"@en, "2026-01-01"^^xsd:date
    def literal(term)
      return term.to_s if PLAIN_DATATYPES.include?(term.datatype)
      quoted = %("#{term.to_s.gsub(/["\\]/) { |char| "\\#{char}" }}")
      return "#{quoted}@#{term.language}" if term.language
      return quoted if term.datatype.nil? || term.datatype == XSD.string
      "#{quoted}^^#{@node.call(term.datatype)[:id]}"
    end

    def one(s, p)
      @g.query({ subject: s, predicate: p }).first&.object
    end

    def list(head)
      items = []
      while head && head != RDF.nil && items.size < 1000
        first = one(head, RDF.first)
        items << first if first
        head = one(head, RDF.rest)
      end
      items
    end

    def join(items, word, seen)
      items.each_with_index.flat_map do |it, i|
        part = render(it, nested: true, seen: seen)
        i.zero? ? part : [{ kw: word }, *part]
      end
    end

    def expression(b, seen)
      if (l = one(b, OWL.intersectionOf)) then join(list(l), "and", seen)
      elsif (l = one(b, OWL.unionOf)) then join(list(l), "or", seen)
      elsif (c = one(b, OWL.complementOf)) then [{ kw: "not" }, *render(c, nested: true, seen: seen)]
      elsif (l = one(b, OWL.oneOf))
        items = list(l).each_with_index.flat_map { |it, i| i.zero? ? render(it, seen: seen) : [{ text: "," }, *render(it, seen: seen)] }
        [{ text: "{" }, *items, { text: "}" }]
      elsif (p = one(b, OWL.onProperty)) then restriction(b, p, seen)
      else [{ text: "(unsupported expression)" }]
      end
    end

    def restriction(b, prop, seen)
      pr = prop.node? && (inv = one(prop, OWL.inverseOf)) ? [{ kw: "inverse" }, *render(inv, nested: true, seen: seen)] : render(prop, seen: seen)
      filler = one(b, OWL.onClass) || one(b, OWL.onDataRange)
      card = lambda do |word, n|
        [*pr, { kw: word }, { literal: n.to_s }, *(filler ? render(filler, nested: true, seen: seen) : [])]
      end
      if (c = one(b, OWL.someValuesFrom)) then [*pr, { kw: "some" }, *render(c, nested: true, seen: seen)]
      elsif (c = one(b, OWL.allValuesFrom)) then [*pr, { kw: "only" }, *render(c, nested: true, seen: seen)]
      elsif (v = one(b, OWL.hasValue)) then [*pr, { kw: "value" }, *render(v, seen: seen)]
      elsif one(b, OWL.hasSelf) then [*pr, { kw: "Self" }]
      elsif (n = one(b, OWL.minCardinality) || one(b, OWL.minQualifiedCardinality)) then card.call("min", n)
      elsif (n = one(b, OWL.maxCardinality) || one(b, OWL.maxQualifiedCardinality)) then card.call("max", n)
      elsif (n = one(b, OWL.cardinality) || one(b, OWL.qualifiedCardinality)) then card.call("exactly", n)
      else [*pr, { text: "(unsupported restriction)" }]
      end
    end
  end
end
