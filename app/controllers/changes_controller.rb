# Applies the changes approved in a review, undoes the last applied change, and makes an undone change again.
class ChangesController < ApplicationController
  OPENS_AFTER_APPLY = %w[add_class add_class_for_concept add_concept add_scheme add_object_property add_datatype_property add_individual rename].freeze

  def create
    ops = Array(params[:ops]).map { |json| JSON.parse(json) }
    raise Ontolin::Error, "select at least one change" if ops.empty?
    changes = apply_ops(ops)
    refused = changes.select { |change| change[:add].empty? && change[:remove].empty? }
    raise Ontolin::Error, not_applied(refused) if refused.size == changes.size
    flash[:alert] = not_applied(refused) if refused.any?
    flash[:reveal] = true
    redirect_to after_apply(changes), status: :see_other
  rescue JSON::ParserError
    raise Ontolin::Error, "invalid change"
  end

  def undo
    WRITE_LOCK.synchronize { current_project.undo }
    redirect_to open_term_or_overview, status: :see_other
  end

  def redo
    WRITE_LOCK.synchronize { current_project.redo }
    redirect_to open_term_or_overview, status: :see_other
  end

  private

  # Why approved changes were not written: the ontology may have changed since they were proposed.
  def not_applied(refused)
    reasons = refused.flat_map { |change| change[:warnings] }.uniq
    "Not applied: #{reasons.join('; ')}"
  end

  # Where to go after an edit: the term it created or renamed, the overview if the open term is gone,
  # otherwise back to the open term.
  def after_apply(changes)
    current = open_entity_id
    created = changes.find { |c| c[:add].any? && OPENS_AFTER_APPLY.include?(c[:op]["action"]) }
    if created
      id = created[:op]["action"] == "rename" ? created[:op]["target"] : created[:op]["subject"]
      helpers.e_path(current_project.compact(edit_project.resolve(id)))
    elsif current.nil? || changes.any? { |c| c[:op]["action"] == "delete_entity" && c[:op]["subject"] == current }
      project_path(current_project)
    else
      helpers.e_path(current)
    end
  end

  # Stay on the open term unless the undo or redo removed it (undo of "add class").
  def open_term_or_overview
    id = open_entity_id
    gone = id.nil? || !current_project.graph.has_subject?(current_project.resolve(id))
    gone ? project_path(current_project) : helpers.e_path(id)
  end

  # The term open in the page the review was submitted from.
  def open_entity_id
    page = URI(request.referer.to_s)
    route = Rails.application.routes.recognize_path(page.path)
    (Rack::Utils.parse_query(page.query)["term"] || route[:id]) if route[:controller] == "entities"
  rescue ActionController::RoutingError, URI::InvalidURIError
    nil
  end
end
