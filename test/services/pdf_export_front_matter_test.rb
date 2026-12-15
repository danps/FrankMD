# frozen_string_literal: true

require "test_helper"

class PdfExportFrontMatterTest < ActiveSupport::TestCase
  FM = PdfExportService::FrontMatter

  test "reads Hugo YAML front matter" do
    data = FM.parse(<<~MD)
      ---
      title: "Resolução de problemas"
      slug: "resolucao"
      date: 2026-12-15T17:00:00+00:00
      draft: false
      tags: [carreira, gestao]
      categories:
        - artigos
      description: Um resumo
      ---

      Corpo
    MD

    assert_equal "Resolução de problemas", data["title"]
    assert_equal Date.new(2026, 12, 15), data["date"]
    assert_equal %w[carreira gestao], data["tags"]
    assert_equal %w[artigos], data["categories"]
    assert_equal "Um resumo", data["description"]
    refute data.key?("slug")
    refute data.key?("draft")
  end

  test "reads Hugo TOML front matter" do
    data = FM.parse(<<~MD)
      +++
      title = "Post em TOML"
      date = 2026-01-02T10:00:00-03:00
      tags = ["a", 'b']
      +++
      Corpo
    MD

    assert_equal "Post em TOML", data["title"]
    assert_equal Date.new(2026, 1, 2), data["date"]
    assert_equal %w[a b], data["tags"]
  end

  test "ignores notes without front matter and broken YAML" do
    assert_equal({}, FM.parse("# Só um título\n\nTexto"))
    assert_equal({}, FM.parse("---\ntitle: [unclosed\n---\n"))
    assert_equal({}, FM.parse(""))
  end

  test "drops empty values and invalid dates" do
    data = FM.parse("---\ntitle: \"\"\ntags: []\ndate: not-a-date\n---\n")
    assert_equal({}, data)
  end
end
