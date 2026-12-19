# Applies the changes approved in a review, and undoes the last applied change.
class ChangesController < ApplicationController
  OPENS_AFTER_APPLY = %w[add_class add_concept add_object_property add_datatype_property add_individual rename].freeze

  def create
    ops = Array(params[:ops]).map { |json| JSON.parse(json) }
    raise Ontolin::Error, "select at least one change" if ops.empty?
    changes = apply_ops(ops)
    flash[:reveal] = true
    redirect_to after_apply(changes), status: :see_other
  rescue JSON::ParserError
    raise Ontolin::Error, "invalid change"
  end

  def undo
    WRITE_LOCK.synchronize { current_project.undo }
    # Stay on the open term unless undoing removed it (undo of "add class").
    id = open_entity_id
    gone = id.nil? || !current_project.graph.has_subject?(current_project.resolve(id))
    redirect_to gone ? project_path(current_project) : helpers.e_path(id), status: :see_other
  end

  private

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

  # The term open in the page the review was submitted from.
  def open_entity_id
    page = URI(request.referer.to_s)
    route = Rails.application.routes.recognize_path(page.path)
    (Rack::Utils.parse_query(page.query)["term"] || route[:id]) if route[:controller] == "entities"
  rescue ActionController::RoutingError, URI::InvalidURIError
    nil
  end
end
