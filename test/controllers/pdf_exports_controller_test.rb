# frozen_string_literal: true

require "test_helper"

class PdfExportsControllerTest < ActionDispatch::IntegrationTest
  def setup
    setup_test_notes_dir
    @original_url = ENV["PDF_RENDER_URL"]
    ENV["PDF_RENDER_URL"] = "http://gotenberg.test:3000"
  end

  def teardown
    @original_url ? ENV["PDF_RENDER_URL"] = @original_url : ENV.delete("PDF_RENDER_URL")
    teardown_test_notes_dir
  end

  test "config reports whether export is enabled" do
    get "/pdf/config", as: :json
    assert_equal true, JSON.parse(response.body)["enabled"]

    ENV.delete("PDF_RENDER_URL")
    get "/pdf/config", as: :json
    assert_equal false, JSON.parse(response.body)["enabled"]
  end

  test "returns the PDF as an attachment named after the note" do
    create_test_note("blog/Resolução.md", "---\ntitle: Título\ntags: [a]\n---\nCorpo")
    PdfExportService.any_instance.expects(:render)
      .with(note_path: "blog/Resolução.md", html: "<p>x</p>", title: "Resolução",
            metadata: { "title" => "Título", "tags" => [ "a" ] })
      .returns("%PDF-1.4")

    post "/pdf", params: { path: "blog/Resolução.md", html: "<p>x</p>" }, as: :json

    assert_response :success
    assert_equal "application/pdf", response.media_type
    assert_equal "%PDF-1.4", response.body
    assert_includes response.headers["Content-Disposition"], "attachment"
    assert_includes response.headers["Content-Disposition"], "Resolu%C3%A7%C3%A3o.pdf"
  end

  test "names Hugo bundles after their folder" do
    create_test_note("blog/2026/meu-post/index.md")
    PdfExportService.any_instance.expects(:render).with(has_entry(:title, "meu-post")).returns("%PDF")

    post "/pdf", params: { path: "blog/2026/meu-post/index.md", html: "<p>x</p>" }, as: :json

    assert_includes response.headers["Content-Disposition"], 'filename="meu-post.pdf"'
  end

  test "returns 404 for a missing note" do
    post "/pdf", params: { path: "missing.md", html: "<p>x</p>" }, as: :json
    assert_response :not_found
  end

  test "refuses the config file" do
    create_test_note(".fed", "theme = dark")
    post "/pdf", params: { path: ".fed", html: "<p>x</p>" }, as: :json
    assert_response :not_found
  end

  test "returns 503 when export is not configured" do
    ENV.delete("PDF_RENDER_URL")
    create_test_note("a.md")

    post "/pdf", params: { path: "a.md", html: "<p>x</p>" }, as: :json

    assert_response :service_unavailable
    assert_equal I18n.t("errors.pdf_export_not_configured"), JSON.parse(response.body)["error"]
  end

  test "returns 502 when the render API fails" do
    create_test_note("a.md")
    PdfExportService.any_instance.stubs(:render).raises(PdfExportService::RenderError)

    post "/pdf", params: { path: "a.md", html: "<p>x</p>" }, as: :json

    assert_response :bad_gateway
  end

  test "the document menu shows Export PDF only when configured" do
    get "/"
    assert_select "button[data-action~='click->app#exportPdf']"

    ENV.delete("PDF_RENDER_URL")
    get "/"
    assert_select "button[data-action~='click->app#exportPdf']", count: 0
  end
end
