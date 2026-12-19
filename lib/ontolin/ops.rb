module Ontolin
  # Edit operations. Both the UI and the LLM speak only this vocabulary;
  # the server turns each op into triples to add/remove and checks references.
  #
  # Every op has the same fields (unused ones are null):
  #   action, subject, target, property, domain, range, text, lang, old_text, old_lang
  module Ops
    ACTIONS = {
      "add_class" => "subject=new class id, target=parent class or null, text=label",
      "add_concept" => "subject=new SKOS concept id, target=broader concept or null, text=prefLabel",
      "add_object_property" => "subject=new property id, domain=class, range=class, text=label",
      "add_datatype_property" => "subject=new property id, domain=class, range=xsd type (e.g. xsd:string), text=label",
      "add_individual" => "subject=new individual id, target=its class, text=label",
      "set_label" => "subject, text, lang (replaces label in that language)",
      "add_alt_label" => "subject, text, lang (synonym, skos:altLabel)",
      "set_definition" => "subject, text, lang (replaces skos:definition in that language)",
      "add_annotation" => "subject, property (e.g. rdfs:label, skos:prefLabel, skos:altLabel, skos:definition, rdfs:comment), text, lang",
      "replace_annotation" => "subject, property, old_text + old_lang (the value to replace), text, lang (the new value)",
      "remove_annotation" => "subject, property, text, lang (the value to remove)",
      "add_subclass_of" => "subject=class, target=parent class",
      "remove_subclass_of" => "subject=class, target=parent class",
      "add_broader" => "subject=concept, target=broader concept",
      "remove_broader" => "subject=concept, target=broader concept",
      "add_related" => "subject=concept, target=related concept",
      "add_exact_match" => "subject, target=IRI it is equivalent to (skos:exactMatch)",
      "add_close_match" => "subject, target=IRI it is close to (skos:closeMatch)",
      "set_domain" => "subject=property, domain=class (replaces)",
      "set_range" => "subject=property, range=class or xsd type (replaces)",
      "add_property_value" => "subject=individual, property, target=IRI value or null, text=literal value",
      "add_include" => "target=file name of another ontology of this project (declares owl:imports from the main ontology)",
      "remove_include" => "target=file name of an imported ontology",
      "rename" => "subject=old id, target=new id (moves every triple)",
      "delete_entity" => "subject (removes every triple that mentions it)"
    }.freeze

    CREATE_ACTIONS = %w[add_class add_concept add_object_property add_datatype_property add_individual].freeze
    FIELDS = %w[action subject target property domain range text lang old_text old_lang].freeze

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
          build(project, graph, op, change)
        rescue Error => e
          change.warnings << e.message
          change.add.clear
          change.remove.clear
        end
        change.remove.uniq!
        change.add.uniq!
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

    def to_json_changes(project, changes)
      fmt = ->(st) { [st.subject, st.predicate, st.object].map { |t| term_str(project, t) }.join(" ") + " ." }
      changes.map do |c|
        { op: c.op, add: c.add.map(&fmt), remove: c.remove.map(&fmt), warnings: c.warnings }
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
        c.warnings << "#{p.compact(s)} already exists" if g.has_subject?(s)
        add.call(RDF.type, type)
      end

      case action
      when "add_class"
        new_entity.call(OWL.Class)
        add.call(RDFS.label, lit) if lit
        add.call(RDFS.subClassOf, ref.call(t)) if t && t != OWL.Thing # implied, as in Protégé
      when "add_concept"
        new_entity.call(SKOS.Concept)
        add.call(SKOS.prefLabel, lit) if lit
        add.call(SKOS.broader, ref.call(t)) if t
      when "add_object_property", "add_datatype_property"
        new_entity.call(action == "add_object_property" ? OWL.ObjectProperty : OWL.DatatypeProperty)
        add.call(RDFS.label, lit) if lit
        d = p.resolve(op["domain"])
        r = p.resolve(op["range"]) || (action == "add_datatype_property" ? XSD.string : nil)
        add.call(RDFS.domain, ref.call(d)) if d
        add.call(RDFS.range, ref.call(r)) if r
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
      when "add_subclass_of" then add.call(RDFS.subClassOf, ref.call(need.call("target", t)))
      when "remove_subclass_of" then c.remove << RDF::Statement(s, RDFS.subClassOf, need.call("target", t))
      when "add_broader" then add.call(SKOS.broader, ref.call(need.call("target", t)))
      when "remove_broader"
        need.call("target", t)
        c.remove << RDF::Statement(s, SKOS.broader, t) << RDF::Statement(t, SKOS.narrower, s)
      when "add_related" then add.call(SKOS.related, ref.call(need.call("target", t)))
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
