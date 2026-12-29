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

  def test_finds_the_link_and_the_file_under_a_column_when_a_row_has_several
    Dir.mktmpdir do |directory|
      %w[a.rb b.rb].each { |name| File.write(File.join(directory, name), "") }
      grid = Tarazed::Grid.new(columns: 60, rows: 1)
      Tarazed::VT.new(grid).feed("a.rb:1 a.rb:2 b.rb:2 http://a.test http://b.test")
      found = (0..48).map { |column| Yildun::Links.at(grid, 0, column, cwd: directory) }
      names = found.map { |link| link && (link[:url] || "#{File.basename(link[:path])}:#{link[:line]}") }
      expected = ["a.rb:1", "a.rb:2", "b.rb:2", "http://a.test", "http://b.test"].flat_map { |name| [name] * name.length + [nil] }
      assert_equal expected, names
    end
  end
end
