# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"

class LinksTest < Minitest::Test
  def test_open_rejects_unsafe_schemes_and_allows_injected_opener
    assert_raises(ArgumentError) { Yildun::Links.open("file:///etc/passwd") }
    opened = nil
    Yildun::Links.open("https://example.test", opener: ->(url) { opened = url })
    assert_equal "https://example.test", opened
  end

  def test_finds_a_file_link_under_any_of_its_columns
    Dir.mktmpdir do |directory|
      File.write(File.join(directory, "a.rb"), "")
      grid = Tarazed::Grid.new(columns: 40, rows: 1)
      Tarazed::VT.new(grid).feed("日 a.rb:12:3 done")

      expected = {path: File.join(directory, "a.rb"), line: 12, column: 3}
      (3..11).each { |column| assert_equal expected, Yildun::Links.at(grid, 0, column, cwd: directory), column }
      [0, 2, 12, 14, 39].each { |column| assert_nil Yildun::Links.at(grid, 0, column, cwd: directory), column }
    end
  end
end
