require "./spec_helper"

describe Sage::Config do
  it "passes markdown options through" do
    data = Sage::FrontMatter::Data.new
    data["markdown"] = YAML.parse("smart: true\nsafe: true")
    config = Sage::Config.new("/x", data)
    config.markdown.smart?.should be_true
    config.markdown.safe?.should be_true
    config.markdown.gfm?.should be_false
    md = Sage::Processors::Markdown.new(config.markdown)
    site = load_fixture("classify")
    ctx = Sage::Chain::Context.new(site, Sage::TemplateEnv.build(site))
    String.new(md.call(%(say "hi" <b>x</b>).to_slice, ctx)).should contain "&quot;hi&quot;".sub("&quot;hi&quot;", "“hi”")
    String.new(md.call(%(<b>x</b>).to_slice, ctx)).should contain "<!-- raw HTML omitted -->"
  end

  it "takes a heading's id from a trailing {#id}, else from its text" do
    md = Sage::Processors::Markdown.new
    site = load_fixture("classify")
    ctx = Sage::Chain::Context.new(site, Sage::TemplateEnv.build(site))
    html = String.new(md.call("## The *Intro* {#intro}\n\n## Plain one\n\n### Again {#intro}\n".to_slice, ctx))
    html.should contain %(<h2 id="intro">The <em>Intro</em></h2>)
    html.should contain %(<h2 id="plain-one">Plain one</h2>)
    html.should contain %(<h3 id="intro-2">Again</h3>)
  end

  it "keeps heading ids unique when a heading's own text ends in a number" do
    site = load_fixture("classify")
    ctx = Sage::Chain::Context.new(site, Sage::TemplateEnv.build(site))
    ids = ->(md : Sage::Processors::Markdown, text : String) { String.new(md.call(text.to_slice, ctx)).scan(/ id="([^"]*)"/).map(&.[1]) }
    ids.call(Sage::Processors::Markdown.new, "# Foo\n\n# Foo\n\n# Foo-2\n\n# Foo\n").should eq ["foo", "foo-2", "foo-2-2", "foo-3"]
    # An id that was asked for wins over a derived one, and html headings take part.
    ids.call(Sage::Processors::Markdown.new, "# Foo\n\n# Bar {#foo}\n\n<h2 id=\"baz\">x</h2>\n\n# Baz\n\n<h2 class=\"c\">Raw</h2>\n").should eq ["foo-2", "foo", "baz", "baz-2", "raw"]

    data = Sage::FrontMatter::Data.new
    data["markdown"] = YAML.parse("source_pos: true")
    ids.call(Sage::Processors::Markdown.new(Sage::Config.new("/x", data).markdown), "# Foo\n").should eq ["foo"]
  end

  it "reads front matter after a byte order mark, with either line ending, and up to the end of the file" do
    {"---\ntitle: A\n---\nbody\n", "\uFEFF---\ntitle: A\n---\nbody\n", "---\r\ntitle: A\r\n---\r\nbody\n"}.each do |source|
      data, body = Sage::FrontMatter.split(source)
      data["title"].as_s.should eq "A"
      body.should eq "body\n"
    end
    Sage::FrontMatter.split("---\ntitle: A\n---").should eq({ {"title" => YAML::Any.new("A")}, "" })
    ["", "-", "--- x\ny", "text\n---\n"].each { |source| Sage::FrontMatter.split(source).should eq({Sage::FrontMatter::Data.new, source}) }
    ["---", "---\n", "---\ntitle: A\n"].each { |source| expect_raises(Sage::Error, /unterminated/) { Sage::FrontMatter.split(source) } }
  end

  it "keeps inline markup between an ampersand and a later semicolon" do
    md = Sage::Processors::Markdown.new
    site = load_fixture("classify")
    ctx = Sage::Chain::Context.new(site, Sage::TemplateEnv.build(site))
    html = String.new(md.call("AT&T and [a link](/x) and `code`; then &mdash; &#65; &amp; &nosuch; R&D\n".to_slice, ctx))
    html.should contain %(AT&amp;T and <a href="/x">a link</a> and <code>code</code>; then — A &amp; &amp;nosuch; R&amp;D)
  end

  it "does not autolink a url that is already the text of an html link" do
    data = Sage::FrontMatter::Data.new
    data["markdown"] = YAML.parse("gfm: true\nautolink: true")
    md = Sage::Processors::Markdown.new(Sage::Config.new("/x", data).markdown)
    site = load_fixture("classify")
    ctx = Sage::Chain::Context.new(site, Sage::TemplateEnv.build(site))
    html = String.new(md.call(%(At <a href="https://e.org/">https://e.org/</a>. Also https://f.org/x and [https://g.org/](/g).\n).to_slice, ctx))
    html.should contain %(At <a href="https://e.org/">https://e.org/</a>. Also <a href="https://f.org/x">https://f.org/x</a> and <a href="/g">https://g.org/</a>.)
  end

  it "turns highlighting off or picks a theme" do
    data = Sage::FrontMatter::Data.new
    data["markdown"] = YAML.parse("highlight: false")
    Sage::Config.new("/x", data).highlight_theme.should be_nil
    data["markdown"] = YAML.parse("highlight: monokai\nline_numbers: true")
    c = Sage::Config.new("/x", data)
    c.highlight_theme.should eq "monokai"
    c.line_numbers?.should be_true
    Sage::Config.new("/x", Sage::FrontMatter::Data.new).highlight_theme.should eq "default-dark"
    expect_raises(Sage::Error, /unknown highlight theme/) { Sage::Processors::Markdown.formatter("no-such-theme", false) }
  end

  it "adds a dark highlighting theme under prefers-color-scheme" do
    data = Sage::FrontMatter::Data.new
    data["markdown"] = YAML.parse("highlight: github\nhighlight_dark: github-dark")
    c = Sage::Config.new("/x", data)
    c.highlight_dark_theme.should eq "github-dark"
    Sage::Config.new("/x", Sage::FrontMatter::Data.new).highlight_dark_theme.should be_nil

    light_only = Sage::Processors::Markdown.new(formatter: Sage::Processors::Markdown.formatter("github", false))
    light_only.css.should_not contain "@media"
    both = Sage::Processors::Markdown.new(formatter: light_only.formatter, dark_formatter: Sage::Processors::Markdown.formatter("github-dark", false))
    both.css.should start_with light_only.css
    both.css.should contain "\n@media (prefers-color-scheme: dark) {.hl-"
    both.css.should contain Sage::Processors::Markdown.css("github-dark")
    expect_raises(Sage::Error, /unknown highlight theme/) { Sage::Processors::Markdown.css("no-such-theme") }
  end

  it "lets templates ask for one highlighting theme by name" do
    site = load_fixture("classify")
    crinja = Sage::TemplateEnv.build(site)
    crinja.from_string(%({{ highlight_css("github-dark") }})).render.should eq Sage::Processors::Markdown.css("github-dark")
    crinja.from_string(%({{ highlight_css() }})).render.should eq Sage::Processors::Markdown.css("default-dark")
    expect_raises(Crinja::RuntimeError, /unknown theme "nope"/) { crinja.from_string(%({{ highlight_css("nope") }})).render }
  end

  it "accepts one theme or a list and rejects missing ones" do
    root = File.join(FIXTURES, "classify")
    data = Sage::FrontMatter::Data.new
    data["theme"] = YAML.parse("basic")
    c = Sage::Config.new(root, data)
    c.themes.should eq ["basic"]
    c.layout_dirs.should eq [File.join(root, "layouts"), File.join(root, "themes/basic/layouts")]
    data["theme"] = YAML.parse("[basic, basic]")
    Sage::Config.new(root, data).themes.should eq ["basic", "basic"]
    data["theme"] = YAML.parse("nope")
    expect_raises(Sage::Error, /theme not found/) { Sage::Config.new(root, data) }
  end

  it "reads the sass output style" do
    data = Sage::FrontMatter::Data.new
    data["sass"] = YAML.parse("style: compressed")
    Sage::Config.new("/x", data).sass_style.should eq "compressed"
    Sage::Processors::Sass.style("compressed").should eq Sass::OutputStyle::COMPRESSED
    expect_raises(Sage::Error, /unknown sass style/) { Sage::Processors::Sass.style("tiny") }
  end

  it "rejects a file that is not a mapping, but not an empty one" do
    root = make_site("no-mapping", {"config.yml" => "just text\n"})
    expect_raises(Sage::Error, /must be a mapping/) { Sage::Config.load(root) }
    File.write(File.join(root, "config.yml"), "# nothing\n")
    Sage::Config.load(root).title.should eq ""
  end

  it "rejects unknown markdown options" do
    data = Sage::FrontMatter::Data.new
    data["markdown"] = YAML.parse("bogus: true")
    expect_raises(Sage::Error, /unknown markdown option bogus/) { Sage::Config.new("/x", data) }
  end
end
