module Ontolin
  # Edit operations. Both the UI and the LLM speak only this vocabulary;
  # the server turns each op into triples to add/remove and checks references.
  #
  # Every op has the same fields (unused ones are null):
  #   action, subject, target, property, domain, range, text, lang, old_text, old_lang
  module Ops
    ACTIONS = {
      "add_class" => "subject=new class id, target=parent class or null, text=label",
      "add_concept" => "subject=new SKOS concept id (null: it is numbered, C0001), target=broader concept, or a concept scheme (the new concept becomes its top concept), or null, text=prefLabel",
      "add_scheme" => "subject=new SKOS concept scheme id (null: it is numbered, S0001), text=prefLabel",
      "add_object_property" => "subject=new property id, domain=class, range=class, target=parent property or null, text=label",
      "add_datatype_property" => "subject=new property id, domain=class, range=xsd type (e.g. xsd:string), target=parent property or null, text=label",
      "add_class_for_concept" => "subject=new class id, target=the SKOS concept the class stands for (the labels are copied, the class points at the concept and sits under the classes of its broader concepts)",
      "link_concept" => "subject and target=a class, property or individual and the SKOS concept that says what it means, in either order (dcterms:subject)",
      "unlink_concept" => "subject and target=a class, property or individual and the SKOS concept it is linked to",
      "add_individual" => "subject=new individual id, target=its class, text=label",
      "set_label" => "subject, text, lang (replaces label in that language)",
      "add_alt_label" => "subject, text, lang (synonym, skos:altLabel)",
      "set_definition" => "subject, text, lang (replaces skos:definition in that language)",
      "add_annotation" => "subject, property (e.g. rdfs:label, skos:prefLabel, skos:altLabel, skos:definition, rdfs:comment), text, lang",
      "replace_annotation" => "subject, property, old_text + old_lang (the value to replace), text, lang (the new value)",
      "remove_annotation" => "subject, property, text, lang (the value to remove)",
      "add_subclass_of" => "subject=class, target=parent class, or text=class expression in Manchester syntax (hasTopping some CheeseTopping)",
      "remove_subclass_of" => "subject=class, target=parent class, or text=the class expression to remove",
      "add_equivalent_class" => "subject=class, target=class, or text=class expression in Manchester syntax (Pizza and (hasTopping some CheeseTopping))",
      "remove_equivalent_class" => "subject=class, target=class, or text=the class expression to remove",
      "add_disjoint_with" => "subject=class, target=class it shares no members with",
      "remove_disjoint_with" => "subject=class, target=class",
      "replace_class_expression" => "subject=class, property=rdfs:subClassOf or owl:equivalentClass, old_text=the class expression to replace, text=the new one",
      "set_constraint" => "subject=class, property, text=how many values its members have, as min..max (1..1, 0..1, 1..*), range=what the values are: a datatype (xsd:date) or a class, or null (a SHACL constraint, checked against the data; replaces the one on that property)",
      "remove_constraint" => "subject=class, property",
      "add_inverse_of" => "subject=object property, target=its inverse property (owl:inverseOf)",
      "remove_inverse_of" => "subject=object property, target=the inverse property",
      "add_broader" => "subject=concept, target=broader concept (a top concept moves down: it stops being a top concept of the schemes the broader concept is in)",
      "remove_broader" => "subject=concept, target=broader concept",
      "add_related" => "subject=concept, target=related concept",
      "remove_related" => "subject=concept, target=related concept",
      "add_in_scheme" => "subject=concept, target=concept scheme (skos:inScheme)",
      "remove_in_scheme" => "subject=concept, target=concept scheme",
      "add_top_concept" => "subject=concept, target=concept scheme it is a top concept of",
      "remove_top_concept" => "subject=concept, target=concept scheme",
      "add_exact_match" => "subject, target=IRI it is equivalent to (skos:exactMatch)",
      "add_close_match" => "subject, target=IRI it is close to (skos:closeMatch)",
      "set_domain" => "subject=property, domain=class (replaces)",
      "set_range" => "subject=property, range=class or xsd type (replaces)",
      "add_property_value" => "subject=individual, property, target=IRI value or null, text=literal value",
      "remove_property_value" => "subject, property, target=the IRI value to remove, or text + lang=the literal value to remove",
      "add_include" => "target=file name of another ontology of this project (declares owl:imports from the main ontology)",
      "remove_include" => "target=file name of an imported ontology",
      "rename" => "subject=old id, target=new id (moves every triple)",
      "delete_entity" => "subject (removes every triple that mentions it)"
    }.freeze

    CREATE_ACTIONS = %w[add_class add_class_for_concept add_concept add_scheme add_object_property add_datatype_property add_individual].freeze
    FIELDS = %w[action subject target property domain range text lang old_text old_lang].freeze
    # The letter the id of a new term starts with when the op gives none: C0001, C0002 ... for concepts,
    # S0001 ... for schemes. Classes and properties are written by name in class expressions, so theirs is always given.
    NUMBERED = { "add_concept" => "C", "add_scheme" => "S" }.freeze

    Change = Struct.new(:op, :add, :remove, :warnings, keyword_init: true)

    module_function

    # Plans ops in order against a copy of the graph, so later ops see earlier ones.
    # Returns [changes, new_graph].
    def plan(project, ops)
      graph = project.fork_graph
      changes = Array(ops).map do |raw|
        op = FIELDS.to_h { |f| [f, blank_to_nil(raw[f] || raw[f.to_sym])] }
        change = Change.new(op: op, add: [], remove: [], warnings: [])
        begin
          number_new_term(project, graph, op)
          build(project, graph, op, change)
        rescue Error => e
          change.warnings << e.message
          change.add.clear
          change.remove.clear
        end
        change.remove.uniq!
        change.add.uniq!
        note_nothing_to_change(graph, change)
        if (refusal = project.refusal(change.add, change.remove))
          change.warnings << refusal
          change.add.clear
          change.remove.clear
        end
        graph.delete(*change.remove)
        graph.insert(*change.add)
        change
      end
      [changes, graph]
    end

    def apply(project, ops)
      changes, = plan(project, ops)
      project.commit(changes.map { |c| [c.add, c.remove] }) if changes.any? { |c| c.add.any? || c.remove.any? }
      changes
    end

    # An op whose statements are all there already (the same change approved twice) changes nothing, and says so.
    def note_nothing_to_change(graph, change)
      return if change.add.empty? || change.remove.any?
      return unless change.add.all? { |statement| graph.has_statement?(statement) }
      change.warnings << "nothing to change: this is already so"
      change.add.clear
    end

    # Gives a new concept or scheme an id when the op has none. The op keeps it, so a reviewed change is applied under the same id.
    def number_new_term(project, graph, op)
      letter = NUMBERED[op["action"]]
      return unless letter && op["subject"].nil?
      raise Error, "#{op["action"]}: give an id or a label" if op["text"].nil?
      op["subject"] = next_id(project, graph, letter)
    end

    # The letter and one more than the highest number in use: C0008 after C0007, also when C0003 has been deleted.
    def next_id(project, graph, letter)
      start = project.resolve(letter).to_s
      numbers = graph.subjects.filter_map do |subject|
        subject.to_s.delete_prefix(start)[/\A\d+\z/]&.to_i if subject.to_s.start_with?(start)
      end
      format("%s%04d", letter, (numbers.max || 0) + 1)
    end

    # A new term takes an id that nothing has: under the id of an existing term, the "new" one would be that term, changed.
    def refuse_existing(project, graph, term)
      raise Error, "#{project.compact(term)} already exists: give the new term another id" if graph.has_subject?(term)
    end

    def to_json_changes(project, changes)
      fmt = ->(st) { [st.subject, st.predicate, st.object].map { |t| term_str(project, t) }.join(" ") + " ." }
      changes.map do |c|
        files = project.files_for(c.add, c.remove).map(&:location)
        { op: c.op, add: c.add.map(&fmt), remove: c.remove.map(&fmt), warnings: c.warnings, files: files }
      end
    end

    def term_str(project, t)
      t.literal? ? t.inspect_literal : (t.uri? ? project.compact(t) : t.to_s)
    end

    def blank_to_nil(v)
      v.nil? || v.to_s.strip.empty? ? nil : v.to_s.gsub("\r\n", "\n").strip # a textarea posts CRLF
    end

    def build(p, g, op, c)
      action = op["action"]
      raise Error, "unknown action: #{action.inspect}" unless ACTIONS.key?(action)
      return build_include(p, g, op, c) if action.end_with?("_include")
      builder = BUILDERS.find { |candidate| candidate.handles?(action) }
      return builder.new(p, g, op, c).build if builder
      s = p.resolve(op["subject"]) or raise Error, "#{action}: subject is required"
      t = p.resolve(op["target"])
      text = op["text"]
      lit = text && RDF::Literal.new(text, language: op["lang"])
      add = ->(pr, o) { c.add << RDF::Statement(s, pr, o) }
      need = ->(field, v) { v or raise Error, "#{action}: #{field} is required" }
      ref = lambda do |uri|
        if uri && p.local?(uri) && !g.has_subject?(uri)
          c.warnings << "#{p.compact(uri)} is not defined yet"
        end
        uri
      end
      new_entity = lambda do |type|
        refuse_existing(p, g, s)
        add.call(RDF.type, type)
      end

      case action
      when "add_class"
        new_entity.call(OWL.Class)
        add.call(RDFS.label, lit) if lit
        add.call(RDFS.subClassOf, ref.call(t)) if t && t != OWL.Thing # implied, as in Protégé
      when "add_object_property", "add_datatype_property"
        new_entity.call(action == "add_object_property" ? OWL.ObjectProperty : OWL.DatatypeProperty)
        add.call(RDFS.label, lit) if lit
        d = p.resolve(op["domain"])
        r = p.resolve(op["range"]) || (action == "add_datatype_property" ? XSD.string : nil)
        add.call(RDFS.domain, ref.call(d)) if d
        add.call(RDFS.range, ref.call(r)) if r
        add.call(RDFS.subPropertyOf, ref.call(t)) if t && !View::TOPS.value?(t) # under the top property anyway, as in Protégé
      when "add_individual"
        new_entity.call(OWL.NamedIndividual)
        add.call(RDF.type, ref.call(need.call("target", t)))
        add.call(RDFS.label, lit) if lit
      when "set_label"
        need.call("text", text)
        # Keep the property the file already uses for this term's label; choose one only when it has no label yet.
        props = [SKOS.prefLabel, RDFS.label]
        prop = props.find { |pr| same_lang(g, s, pr, op["lang"]).any? } ||
               props.find { |pr| g.query({ subject: s, predicate: pr }).any? } ||
               (g.has_statement?(RDF::Statement(s, RDF.type, SKOS.Concept)) ? SKOS.prefLabel : RDFS.label)
        props.each do |pr|
          c.remove.concat(same_lang(g, s, pr, op["lang"]))
        end
        add.call(prop, lit)
      when "add_alt_label"
        add.call(SKOS.altLabel, need.call("text", lit))
      when "set_definition"
        need.call("text", text)
        c.remove.concat(same_lang(g, s, SKOS.definition, op["lang"]))
        add.call(SKOS.definition, lit)
      when "add_annotation"
        add.call(need.call("property", p.resolve(op["property"])), need.call("text", lit))
      when "replace_annotation"
        pr = need.call("property", p.resolve(op["property"]))
        old = literals(g, s, pr, need.call("old_text", op["old_text"]), op["old_lang"])
        raise Error, "#{p.compact(pr)} #{op["old_text"].inspect} not found on #{p.compact(s)}" if old.empty?
        c.remove.concat(old)
        typed = old.first.object.datatype if !op["lang"] && !old.first.object.language # a typed value keeps its datatype
        add.call(pr, typed ? RDF::Literal.new(need.call("text", text), datatype: typed) : need.call("text", lit))
      when "remove_annotation"
        pr = need.call("property", p.resolve(op["property"]))
        old = literals(g, s, pr, need.call("text", text), op["lang"])
        raise Error, "#{p.compact(pr)} #{text.inspect} not found on #{p.compact(s)}" if old.empty?
        c.remove.concat(old)
      when "remove_broader"
        need.call("target", t)
        c.remove << RDF::Statement(s, SKOS.broader, t) << RDF::Statement(t, SKOS.narrower, s)
      when "add_exact_match" then add.call(SKOS.exactMatch, need.call("target", t))
      when "add_close_match" then add.call(SKOS.closeMatch, need.call("target", t))
      when "set_domain", "set_range"
        pr = action == "set_domain" ? RDFS.domain : RDFS.range
        v = need.call(action.sub("set_", ""), p.resolve(op[action.sub("set_", "")]))
        c.remove.concat(g.query({ subject: s, predicate: pr }).to_a)
        add.call(pr, ref.call(v))
      when "add_property_value"
        pr = need.call("property", p.resolve(op["property"]))
        ref.call(pr)
        add.call(pr, t ? ref.call(t) : need.call("target or text", lit))
      when "remove_property_value"
        pr = need.call("property", p.resolve(op["property"]))
        old = t ? g.query({ subject: s, predicate: pr, object: t }).to_a : literals(g, s, pr, need.call("target or text", text), op["lang"])
        raise Error, "#{p.compact(s)} has no such #{p.compact(pr)}" if old.empty?
        c.remove.concat(old)
      when "rename"
        need.call("target", t)
        raise Error, "#{p.compact(t)} already exists" if g.has_subject?(t)
        mentions(g, s).each do |st|
          c.remove << st
          c.add << RDF::Statement(*[st.subject, st.predicate, st.object].map { |x| x == s ? t : x })
        end
      when "delete_entity"
        c.remove.concat(mentions(g, s))
      end
      raise Error, "#{p.compact(s)} not found" if %w[rename delete_entity].include?(action) && c.remove.empty?
      if !(CREATE_ACTIONS + %w[rename delete_entity]).include?(action) && !g.has_subject?(s)
        c.warnings << "#{p.compact(s)} is not defined yet"
      end
    end

    # An include is an owl:imports from the main ontology to another ontology of the project.
    # Every ontology of a project is read anyway; the import says so to other tools.
    def build_include(p, g, op, c)
      name = op["target"] or raise Error, "#{op["action"]}: target (an ontology's file name) is required"
      raise Error, "an ontology cannot import itself" if name == p.main.name
      other = p.ontology(name) or raise Error, "no ontology named #{name} in this project"
      ontology = p.main.ontology_iri
      if op["action"] == "add_include"
        declared = RDF::Statement(ontology, RDF.type, OWL.Ontology)
        c.add << declared unless g.has_statement?(declared)
        import = RDF::Statement(ontology, OWL.imports, other.ontology_iri)
        c.warnings << "#{name} is already imported" if g.has_statement?(import)
        c.add << import
      else
        iris = other.ontology_iris
        c.remove.concat(g.query({ subject: ontology, predicate: OWL.imports }).select { |st| iris.include?(Ontology.normalize_iri(st.object)) })
        raise Error, "#{name} is not imported" if c.remove.empty?
      end
    end

    def same_lang(g, s, pr, lang)
      g.query({ subject: s, predicate: pr }).select { |st| st.object.literal? && st.object.language.to_s == lang.to_s }
    end

    # The literal values of a property with this text and language.
    def literals(g, s, pr, text, lang)
      same_lang(g, s, pr, lang).select { |st| st.object.to_s.gsub("\r\n", "\n").strip == text }
    end

    def mentions(g, uri)
      g.query({ subject: uri }).to_a + g.query({ predicate: uri }).to_a + g.query({ object: uri }).to_a
    end
  end
end

require_relative "ops/builder"
require_relative "ops/class_axioms"
require_relative "ops/property_axioms"
require_relative "ops/taxonomy"
require_relative "ops/concept_links"
require_relative "ops/constraints"
require_relative "ops/move"

module Ontolin
  module Ops
    # The ops that are built by a class of their own (see Ops::Builder); the others are built in Ops.build.
    BUILDERS = [ClassAxioms, PropertyAxioms, Taxonomy, ConceptLinks, Constraints].freeze
  end
end
