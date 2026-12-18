# Proposed changes: ops planned against the ontology and shown as a diff. Nothing is saved here.
class ReviewsController < ApplicationController
  # From an edit dialog (one op) or from a plain-language request (the LLM proposes the ops).
  def create
    if params[:op]
      op = params.require(:op).permit(*Ontolin::Ops::FIELDS).to_h
      op["text"] = op["subject"] if op["text"].blank? && %w[add_class add_concept].include?(op["action"])
      show [op], params[:summary]
    else
      text = params[:text].to_s.strip
      raise Ontolin::Error, "describe the change first" if text.empty?
      result = Ontolin::LLM.propose(ontology_view.listing, text)
      show result["ops"], result["summary"]
    end
  end

  def destroy
    render turbo_stream: turbo_stream.update("review", "")
  end

  private

  def show(ops, summary)
    render turbo_stream: [
      turbo_stream.update("review", partial: "reviews/review", locals: { changes: changes_for(ops), summary: summary }),
      turbo_stream.update("error", "")
    ]
  end
end
