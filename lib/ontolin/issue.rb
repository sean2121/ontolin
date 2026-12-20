module Ontolin
  # Something a check found (see SkosCheck and ShaclCheck).
  # level: :error or :warning; rule: a short code ("S14", "sh:minCount"); title: what the rule is about;
  # terms: the terms the issue is about, the first one being where to fix it.
  Issue = Struct.new(:level, :rule, :title, :terms, :message, keyword_init: true)
end
