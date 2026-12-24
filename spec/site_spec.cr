require "./spec_helper"

describe Sage::Site do
  site = load_fixture("classify")
  home = site.home

  it "makes the content root the home page, a list" do
    home.home?.should be_true
    home.kind.list?.should be_true
    home.url.should eq "/"
    home.title.should eq "Home"
    home.synthetic?.should be_false
  end

  it "treats a single file as a directory page" do
    about = site.find("about").not_nil!
    about.kind.page?.should be_true
    about.url.should eq "/about/"
    about.output_dir.should eq "about"
    about.parent.should eq home
  end

  it "gives resource directories without pages to the nearest ancestor page" do
    home.resources.map(&.rel_path).sort!.should eq ["about/photo.png", "assets/a.css", "feed.xml"]
    feed = home.resource("feed.xml").not_nil!
    feed.resolved.processed?.should be_true
    feed.url.should eq "/feed.xml"
  end

  it "synthesizes a section for a directory without an index that holds pages" do
    blog = site.find("blog").not_nil!
    blog.synthetic?.should be_true
    blog.kind.list?.should be_true
    blog.children.map(&.title).should eq ["Later", "Hello", "Shortcodes"] # date descending
    docs = site.find("docs").not_nil!
    docs.synthetic?.should be_true
    site.find("docs/intro").not_nil!.parent.should eq docs
  end

  it "attaches resources, including nested directories, to the page directory" do
    hello = site.find("blog/hello").not_nil!
    hello.resources.map(&.rel_path).sort!.should eq ["attach/data.txt", "img/x.png", "summary.txt"]
    hello.resource("img/x.png").not_nil!.url.should eq "/blog/hello/img/x.png"
  end

  it "skips drafts unless asked" do
    site.find("blog/hidden").should be_nil
    load_fixture("classify", drafts: true).find("blog/hidden").should_not be_nil
  end

  it "orders siblings by weight, then date descending, then title" do
    home.children.map(&.title).should eq ["About", "All tags", "Blog", "Custom", "Docs", "Section"]
    hello = site.find("blog/hello").not_nil!
    hello.next.not_nil!.title.should eq "Later"
    hello.prev.not_nil!.title.should eq "Shortcodes"
  end

  it "builds taxonomy and term pages as lists, reusing a real page at the taxonomy path" do
    tags = site.taxonomy_pages["tags"]
    tags.kind.list?.should be_true
    tags.taxonomy.should eq "tags"
    tags.term.should be_nil
    tags.synthetic?.should be_false
    tags.title.should eq "All tags"
    tags.pages.map(&.term).should eq ["a", "b", "cascaded"]
    site.sections.map(&.title).should eq ["Blog", "Docs", "Section"]
    a = site.find("tags/a").not_nil!
    a.kind.list?.should be_true
    a.term.should eq "a"
    a.pages.map(&.title).should eq ["Later", "Hello"]
    site.find("blog/hello").not_nil!.terms_for("tags").map(&.url).should eq ["/tags/a/", "/tags/b/"]
    site.taxonomy_pages.has_key?("categories").should be_false
  end

  it "applies a section's slug to everything below it" do
    site.find("sec").not_nil!.url.should eq "/renamed/"
    site.find("sec/child").not_nil!.url.should eq "/renamed/child/"
  end

  it "applies permalink patterns to regular pages of a section, and url overrides" do
    site.find("docs/intro").not_nil!.url.should eq "/d/intro/"
    site.find("docs").not_nil!.url.should eq "/docs/"
    custom = site.find("custom").not_nil!
    custom.url.should eq "/c/u/"
    custom.aliases.should eq ["/old-custom/", "/old.html"]
  end

  it "cascades front matter from config and sections, nearest wins" do
    site.find("about").not_nil!.data["author"].as_s.should eq "Site"
    child = site.find("sec/child").not_nil!
    child.data["author"].as_s.should eq "Section"
    child.terms_for("tags").map(&.term).should eq ["cascaded"]
    site.find("sec").not_nil!.data["author"].as_s.should eq "Section"
  end

  it "reads outputs from front matter and cascades it into synthesized pages" do
    site.find("about").not_nil!.outputs.should be_nil
    site.find("docs/intro").not_nil!.outputs.should eq ["html"]
    site.find("sec/silent").not_nil!.outputs.should eq [] of String
    site.find("tags/a").not_nil!.outputs.should eq ["html"] # synthesized after the first cascade pass
    site.find("sec").not_nil!.children.map(&.title).should contain "Silent"
  end

  it "finds pages by several spellings of their content path" do
    ["blog/hello", "/blog/hello/", "blog/hello/index.md", "about.md", "about"].each do |ref|
      site.find(ref).should_not be_nil
    end
    site.find("").should eq home
  end

  it "leaves out drafts that are drafts by cascade" do
    files = {
      "content/wip/index.md"  => "---\ncascade: {draft: true}\n---\n",
      "content/wip/a.md"      => "a",
      "content/open/index.md" => "",
      "content/open/a.md"     => "a",
      "content/open/b.md"     => "---\ndraft: true\n---\n",
      "content/done/index.md" => "---\ndraft: false\ncascade: {draft: true}\n---\n",
      "content/done/ready.md" => "---\ndraft: false\n---\n",
      "content/done/later.md" => "",
    }
    root = make_site("cascade-draft", files)
    dirs = ->(drafts : Bool) { Sage::Site.new(Sage::Config.load(root), drafts: drafts).pages.map(&.dir).sort! }
    dirs.call(false).should eq ["", "done", "done/ready", "open", "open/a"]
    dirs.call(true).should eq ["", "done", "done/later", "done/ready", "open", "open/a", "open/b", "wip", "wip/a"]
    # What a build publishes is what `sage pages --published` lists.
    Sage::Listing.pages(root, ["draft!=true"]).map(&.dir).sort!.should eq dirs.call(false)

    root = make_site("cascade-draft", {"config.yml" => "cascade: {draft: true}\n", "content/a.md" => "a", "content/b.md" => "---\ndraft: false\n---\n"})
    dirs.call(false).should eq ["", "b"]
    Sage::Site.new(Sage::Config.load(root)).home.synthetic?.should be_true
    root = make_site("cascade-draft", {"content/index.md" => "---\ncascade: {draft: true}\n---\n", "content/a.md" => "a"})
    dirs.call(false).should eq [""]
  end

  it "understands a quoted draft key, as the draft filter does" do
    root = make_site("quoted-draft", {
      "content/a.md" => "---\ndraft: 'true'\n---\n", "content/b.md" => "---\ndraft: 'false'\n---\n",
      "content/s/index.md" => "---\ndraft: false\ncascade: {draft: 'yes'}\n---\n", "content/s/c.md" => "",
    })
    Sage::Site.new(Sage::Config.load(root)).pages.map(&.dir).sort!.should eq ["", "b", "s"]
    Sage::Listing.pages(root, ["draft=true"]).map(&.dir).should eq ["a"]
  end

  it "takes a dotted version for a directory, and rejects a file format nothing provides" do
    root = make_site("version", {"content/a.md" => "---\nurl: /docs/v1.0\naliases: [/old/v0.9]\n---\na"})
    output = Sage::Builder.build(root, log: IO::Memory.new).config.output_dir
    File.read(File.join(output, "docs/v1.0/index.html")).should contain "<p>a</p>"
    File.exists?(File.join(output, "old/v0.9/index.html")).should be_true
    expect_raises(Sage::Error, /a\.md: url \/docs\/node\.js names a file of format js/) do
      build_site("version", {"content/a.md" => "---\nurl: /docs/node.js\n---\na"})
    end
    build_site("version", {"content/a.md" => "---\nurl: /docs/node.js\noutputs: []\n---\na"})
  end

  it "tells attributes of links and headings apart" do
    page = site.find("about").not_nil!
    html = %(<h2 data-id="no" id="yes">A</h2><h3 class="k" id='q'>B</h3><a data-href="no" href="/go?u=https://x.test">r</a>) +
           %(<a class="c" href='//cdn.test/x'>c</a><a name="n">n</a><a href="HTTPS://y.test">y</a>)
    page.set_content("html", html.to_slice)
    page.headings.map(&.id).should eq ["yes", "q"]
    page.links.map { |l| {l.url, l.external?} }.should eq [{"/go?u=https://x.test", false}, {"//cdn.test/x", true}, {"HTTPS://y.test", true}]
  end

  it "takes unquoted numbers as names" do
    root = make_site("numbers", {"config.yml" => "title: 42\ntaxonomies: [2020]\n", "content/y.md" => "---\ntitle: 1984\nslug: 2024\n---\n"})
    numbers = Sage::Site.new(Sage::Config.load(root))
    numbers.config.title.should eq "42"
    numbers.config.taxonomies.should eq ["2020"]
    page = numbers.find("y").not_nil!
    page.title.should eq "1984"
    page.url.should eq "/2024/"
    numbers.find("2024").should eq page
  end

  it "lists a page once per term, and gives terms without ascii letters pages of their own" do
    root = make_site("terms", {
      "content/a.md" => "---\ntags: [x, x, Y, y, 日本語, 中文, '++']\n---\n", "content/b.md" => "---\ntags: [日本語]\n---\n",
    })
    terms = Sage::Site.new(Sage::Config.load(root))
    terms.find("tags/x").not_nil!.pages.size.should eq 1
    terms.find("tags/y").not_nil!.pages.size.should eq 1
    terms.find("tags/日本語").not_nil!.pages.map(&.dir).should eq ["a", "b"]
    terms.taxonomy_pages["tags"].pages.map(&.url).sort!.should eq ["/tags/2b2b/", "/tags/x/", "/tags/y/", "/tags/中文/", "/tags/日本語/"]
  end

  it "orders quoted dates like unquoted ones" do
    root = make_site("dates", {
      "content/p/a.md" => "---\ndate: '2024-01-02'\n---\n", "content/p/b.md" => "---\ndate: 2024-03-01\n---\n",
      "content/p/c.md" => "---\ndate: '2024-02-01T10:00:00Z'\n---\n", "content/p/d.md" => "---\ndate: '2024-02-31'\n---\n",
      "content/p/e.md" => "---\ndate: '2024-01-15 10:00'\n---\n",
    })
    dates = Sage::Site.new(Sage::Config.load(root))
    dates.find("p").not_nil!.pages.map(&.dir).should eq ["p/b", "p/c", "p/e", "p/a", "p/d"]
    dates.find("p/d").not_nil!.date.should be_nil
    dates.find("p/b").not_nil!.next.should be_nil
    dates.find("p/b").not_nil!.prev.should eq dates.find("p/c")
    dates.find("p/d").not_nil!.next.should eq dates.find("p/a")
    dates.find("p/d").not_nil!.prev.should be_nil
  end

  it "puts resources and further list pages of a file url into its directory" do
    root = make_site("file-url", {
      "content/b/index.md" => "---\nurl: /x/b.html\npaginate: 1\n---\n", "content/b/i.png" => "i",
      "content/b/p.md" => "p", "content/b/q.md" => "q", "layouts/list.html.j2" => "{{ paginator.next_url }}",
    })
    built = Sage::Builder.build(root, log: IO::Memory.new)
    page = built.find("b").not_nil!
    page.url.should eq "/x/b.html"
    page.resource("i.png").not_nil!.url.should eq "/x/i.png"
    File.read(File.join(built.config.output_dir, "x/b.html")).should eq "/x/page/2/"
    File.exists?(File.join(built.config.output_dir, "x/page/2/index.html")).should be_true
    File.exists?(File.join(built.config.output_dir, "x/i.png")).should be_true
  end

  it "summarizes a page by its first paragraph, not by code before it" do
    page = site.find("about").not_nil!
    page.set_content("html", "<pre class=\"x\"><code>ls</code></pre>\n<p>First<br />line.</p>".to_slice)
    page.summary.should eq "Firstline."
    page.plain.should eq "ls\n\nFirst\nline."
    page.set_content("html", "<p class=\"y\">Other</p>".to_slice)
    page.summary.should eq "Other"
    page.plain.should eq "Other"
  end

  it "rejects two pages that map to the same url" do
    expect_raises(Sage::Error, /two pages map to \/about\//) { load_fixture("collision") }
  end
end
