# frozen_string_literal: true

# PDF export of a note through the configured render API (see PdfExportService).
class PdfExportsController < ApplicationController
  # GET /pdf/config
  def status
    render json: { enabled: Config.new.feature_available?("pdf_export") }
  end

  # POST /pdf
  # Params: path (note path), html (rendered preview HTML)
  def create
    note = Note.find(params[:path].to_s)
    raise NotesService::NotFoundError unless note.path.end_with?(".md")

    title = File.basename(note.path, ".md")
    pdf = PdfExportService.new.render(note_path: note.path, html: params[:html].to_s, title: title)

    send_data pdf, type: "application/pdf", filename: "#{title}.pdf", disposition: "attachment"
  rescue NotesService::NotFoundError, NotesService::InvalidPathError
    render json: { error: t("errors.note_not_found") }, status: :not_found
  rescue PdfExportService::NotConfiguredError
    render json: { error: t("errors.pdf_export_not_configured") }, status: :service_unavailable
  rescue PdfExportService::InvalidInputError
    render json: { error: t("errors.pdf_export_invalid") }, status: :unprocessable_entity
  rescue PdfExportService::RenderError
    render json: { error: t("errors.pdf_export_failed") }, status: :bad_gateway
  end
end
