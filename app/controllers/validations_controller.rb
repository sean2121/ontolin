# What the checks (SKOS and SHACL) find in the project (in the ontology in scope, when there is one), grouped by rule.
class ValidationsController < ApplicationController
  SHOWN_PER_RULE = 200

  def show
    issues = checks.flat_map(&:issues)
    issues = issues.select { |issue| issue.terms.empty? || ontology_view.in_scope?(issue.terms.first) } if scope
    @errors = issues.count { |issue| issue.level == :error }
    @warnings = issues.size - @errors
    @groups = issues.group_by(&:rule)
  end
end
