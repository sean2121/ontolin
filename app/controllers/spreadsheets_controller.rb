# The taxonomy as an Excel workbook (see Ontolin::Spreadsheet): download it, edit it in Excel, import it again.
class SpreadsheetsController < ApplicationController
  def show
    view = ontology_view
    terms = { "Concepts" => view.subjects_of("concept"), "Schemes" => view.subjects_of("scheme") }
    workbook = Ontolin::Spreadsheet::Export.new(current_project, terms).to_xlsx
    send_data workbook, type: Ontolin::Spreadsheet::MIME_TYPE, filename: "#{current_project.name}-concepts.xlsx"
  end

  # The import is one edit (Undo takes it back). The checks are shown next: a workbook can bring in what they catch.
  def create
    file = params[:file]
    raise Ontolin::Error, "choose an Excel file (.xlsx) to import" unless file.respond_to?(:path)
    result = WRITE_LOCK.synchronize { Ontolin::Spreadsheet::Import.new(edit_project, file.path).run }
    flash[:notice] = "Imported #{helpers.pluralize(result.rows, 'row')}: #{helpers.pluralize(result.created, 'new term')}, " \
                     "#{helpers.pluralize(result.added, 'statement')} added, #{result.removed} removed."
    redirect_to project_validation_path(current_project), status: :see_other
  end
end
