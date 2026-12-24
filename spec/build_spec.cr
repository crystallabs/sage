require "./spec_helper"

describe Sage::Builder do
  describe "classify fixture" do
    site = Sage::Builder.build(File.join(FIXTURES, "classify"), clean: true, log: IO::Memory.new)
    outdir = site.config.output_dir

    it "writes pages, resources and processed resources next to each other" do
      File.read(File.join(outdir, "blog/hello/index.html")).should contain %(<img src="./img/x.png")
      File.exists?(File.join(outdir, "blog/hello/img/x.png")).should be_true
      File.read(File.join(outdir, "blog/hello/attach/data.txt")).should eq "site=Classify page=Hello"
      File.read(File.join(outdir, "feed.xml")).should eq site.pages.size.to_s
      File.exists?(File.join(outdir, "about/photo.png")).should be_true
    end

    it "renders every format that has a matching layout" do
      xml = File.read(File.join(outdir, "blog/index.xml"))
      xml.should contain "<item><p>later</p>"
      xml.should contain "<item><p>hello"
      File.exists?(File.join(outdir, "blog/hello/index.xml")).should be_false
    end

    it "reaches formats through converters, for resources and for layouts" do
      File.read(File.join(outdir, "blog/hello/summary.txt")).should eq "Summary\n\nOf Hello.\n"
      File.read(File.join(outdir, "about/index.txt")).should eq "About\nabout\n"
      File.exists?(File.join(outdir, "blog/index.txt")).should be_false # no list.txt layout
    end

    it "imports shortcode macros everywhere, with call blocks and the page store" do
      html = File.read(File.join(outdir, "blog/sc/index.html"))
      html.should contain %(<a href="https://x.test/a">A &quot;quoted&quot; name</a>)
      html.should contain %(<a href="https://x.test/b">B</a>)
      html.should contain "<q>line one\nline two (me)</q>"
      html.should contain "hi 1"
      html.should contain "<https://x.test/a><https://x.test/b>"
    end

    it "extracts links, headings and a summary from the rendered html" do
      html = File.read(File.join(outdir, "blog/sc/index.html"))
      html.should contain %([A "quoted" name=https://x.test/a!][B=https://x.test/b!][plain=/about/])
      html.should contain %(<h1 id="first">First</h1>)
      html.should contain %(<h1 id="first-2">First</h1>)
      html.should contain "(#first=1)(#first-2=2)(#sub=2.1)(#deep=2.1.0.1)(#third=3)"
      html.should contain %(|See A "quoted" name and B and plain.|)
    end

    it "paginates html list pages" do
      File.read(File.join(outdir, "blog/index.html")).should contain "[Later][Hello]1/2 next=/blog/page/2/"
      File.read(File.join(outdir, "blog/page/2/index.html")).should contain "[Shortcodes]2/2 prev=/blog/"
      File.read(File.join(outdir, "blog/index.xml")).should contain "<item><p>later</p>" # feeds are not paginated
      File.exists?(File.join(outdir, "docs/page/2/index.html")).should be_false
    end

    it "writes pages under their parent's slug" do
      File.exists?(File.join(outdir, "renamed/child/index.html")).should be_true
      File.exists?(File.join(outdir, "sec")).should be_false
    end

    it "writes alias redirect pages" do
      File.read(File.join(outdir, "old.html")).should contain "/c/u/"
      File.exists?(File.join(outdir, "c/u/index.html")).should be_true
      File.exists?(File.join(outdir, "d/intro/index.html")).should be_true
    end

    it "highlights fenced code and leaves unknown languages plain" do
      html = File.read(File.join(outdir, "blog/sc/index.html"))
      html.should contain %(<span class="hl-)
      html.should contain %(<code class="language-nosuchlang">raw)
    end

    it "falls back to theme layouts, static files, data and macros, with the site winning" do
      File.read(File.join(outdir, "about/index.html")).should start_with "<p>About</p>" # site layout, not THEME-PAGE
      alias_html = File.read(File.join(outdir, "old-custom/index.html"))
      alias_html.should eq %(THEME-ALIAS /old-custom/ -> /c/u/ [Basic] from-theme <a href="u">t</a>)
      File.read(File.join(outdir, "css/theme.css")).should eq "theme{}"
      File.read(File.join(outdir, "css/site.css")).should contain ".nested .child" # site's site.css.scss beats theme's site.css
    end

    it "compiles scss in static directories, with private partials and theme imports" do
      css = File.read(File.join(outdir, "css/site.css"))
      css.should contain "color: #123456"   # from the site's own _vars.scss
      css.should contain ".nested .child"   # nesting compiled
      css.should contain "theme-mixin: yes" # imported from the theme's static dir
      File.exists?(File.join(outdir, "css/_vars.scss")).should be_false
      File.exists?(File.join(outdir, "css/_theme_mixins.scss")).should be_false
      File.exists?(File.join(outdir, "css/site.css.scss")).should be_false
      File.read(File.join(outdir, "css/theme.css")).should eq "theme{}"
    end

    it "restricts a page to the formats named in outputs, and to none for an empty list" do
      File.exists?(File.join(outdir, "d/intro/index.html")).should be_true
      File.exists?(File.join(outdir, "d/intro/index.txt")).should be_false       # outputs: [html]
      File.exists?(File.join(outdir, "renamed/silent")).should be_false          # outputs: []
      File.read(File.join(outdir, "renamed/index.html")).should contain "Silent" # still listed
      File.exists?(File.join(outdir, "tags/index.xml")).should be_false          # cascaded onto itself
      File.exists?(File.join(outdir, "tags/a/index.xml")).should be_false        # and onto the term pages
      File.exists?(File.join(outdir, "tags/a/index.html")).should be_true
    end

    it "does not write drafts" do
      File.exists?(File.join(outdir, "blog/hidden/index.html")).should be_false
    end
  end

  describe "rebuilds" do
    root = File.join(FIXTURES, "classify")
    it "leaves unchanged files alone unless asked to touch them" do
      site = Sage::Builder.build(root, clean: true, log: IO::Memory.new)
      path = File.join(site.config.output_dir, "about/index.html")
      before = File.info(path).modification_time
      sleep 20.milliseconds
      log = IO::Memory.new
      Sage::Builder.build(root, log: log)
      log.to_s.should match(/: 0 written, \d+ unchanged/)
      File.info(path).modification_time.should eq before
      Sage::Builder.build(root, touch: true, log: IO::Memory.new)
      File.info(path).modification_time.should be > before
    end

    it "lists orphaned output files without building" do
      site = Sage::Builder.build(root, clean: true, log: IO::Memory.new)
      outdir = site.config.output_dir
      Sage::Builder.orphans(root).should eq [] of String

      stray = File.join(outdir, "old/leftover.html")
      hidden = File.join(outdir, ".stale")
      Dir.mkdir_p(File.dirname(stray))
      File.write(stray, "x")
      File.write(hidden, "x")
      removed = File.join(outdir, "about/index.html")
      File.delete(removed)

      list = Sage::Builder.orphans(root)
      list.should eq [hidden, stray]
      File.exists?(removed).should be_false # nothing was built

      d = Sage::Builder.diff(root)
      d.dir.should eq outdir
      io = IO::Memory.new
      Sage::Builder.print_diff(d, io, :extra, true, base: outdir).should be_true
      io.to_s.should eq ".stale\nold/leftover.html\n"
      io = IO::Memory.new
      Sage::Builder.print_diff(d, io, :extra, true, nul: true, base: outdir)
      io.to_s.should eq ".stale\0old/leftover.html\0"
    end

    it "compares the plan with another directory without building" do
      Sage::Builder.build(root, clean: true, log: IO::Memory.new)
      other = File.join(FIXTURES, "..", "out", "diff[*]") # no glob may choke on the name
      FileUtils.rm_rf(other)
      FileUtils.cp_r(Sage::Config.load(root).output_dir, other)
      File.rename(File.join(other, "about/index.html"), File.join(other, "About.html"))
      File.delete(File.join(other, "docs/index.html"))
      File.write(File.join(other, "stray.html"), "x")
      Dir.mkdir_p(File.join(other, "gen"))
      File.write(File.join(other, "gen/x.bak"), "x")

      Sage::Builder.diff(root).empty?.should be_true # the output directory itself

      d = Sage::Builder.diff(root, other)
      d.dir.should eq other
      d.extra.should eq ["About.html", "gen/x.bak", "stray.html"]
      d.missing.map(&.rel).should eq ["about/index.html", "docs/index.html"]
      d.renamed.map { |r, j| {r, j.rel} }.should eq [{"About.html", "about/index.html"}]
      File.exists?(File.join(other, "docs/index.html")).should be_false # nothing was built

      Sage::Builder.diff(root, other, strict: true).renamed.should be_empty
      Sage::Builder.diff(root, other, ["*.bak"]).extra.should eq ["About.html", "stray.html"]
      Sage::Builder.diff(root, other, ["gen"]).extra.should eq ["About.html", "stray.html"]
      Sage::Builder.diff(root, other, ["gen/"]).extra.should eq ["About.html", "stray.html"]
      Sage::Builder.diff(root, other, ["gen/*.bak", "docs/index.html"]).missing.map(&.rel).should eq ["about/index.html"]

      io = IO::Memory.new
      Sage::Builder.print_diff(d, io, base: root).should be_true
      io.to_s.should eq "~ About.html\tabout/index.html\n+ docs/index.html\tlist /docs/\n- gen/x.bak\n- stray.html\n"
      io = IO::Memory.new
      Sage::Builder.print_diff(d, io, :missing, base: File.dirname(other))
      io.to_s.should eq "diff[*]/about/index.html\t../fixtures/classify/content/about.md\ndiff[*]/docs/index.html\tlist /docs/\n"
      io = IO::Memory.new
      Sage::Builder.print_diff(d, io, :missing, true, base: other)
      io.to_s.should eq "about/index.html\ndocs/index.html\n"
    end

    it "overrides the base url" do
      site = Sage::Builder.build(root, base_url: "https://preview.test", log: IO::Memory.new)
      site.config.base_url.should eq "https://preview.test/"
      site.absolute_url("/x/").should eq "https://preview.test/x/"
    end
  end

  describe "output directory" do
    it "refuses to clean a directory that holds the site's sources" do
      {".", "content", "..", "static"}.each do |dir|
        root = make_site("clean", {"config.yml" => "output_dir: #{dir}\n", "static/a.css" => "a{}"})
        expect_raises(Sage::Error, /--clean would delete/) { Sage::Builder.build(root, clean: true, log: IO::Memory.new) }
        File.exists?(File.join(root, "content/index.md")).should be_true
        File.exists?(File.join(root, "static/a.css")).should be_true
      end
    end

    it "refuses to list orphans in a directory that holds the site's sources" do
      root = make_site("orphans-root", {"config.yml" => "output_dir: .\n"})
      expect_raises(Sage::Error, /listed as orphans/) { Sage::Builder.orphans(root) }
      expect_raises(Sage::Error, /listed as orphans/) { Sage::Builder.diff(root) }
      Sage::Builder.diff(root, File.join(root, "content")).extra.should eq ["index.md"]
    end

    it "does not take a page for an orphan because of how its url is spelled" do
      root = make_site("spelling", {
        "config.yml" => "permalinks: {p: '/:title/:slug/'}\n",
        "content/a.md" => "---\nurl: //a//./b/\naliases: [//old//x/]\n---\na", "content/c.md" => "---\nslug: /c/d/\n---\nc",
        "content/p/q.md" => "---\ntitle: '?!'\n---\n", "content/f.md" => "---\nurl: x//f.html\n---\nf",
      })
      site = Sage::Builder.build(root, log: IO::Memory.new)
      Sage::Builder.orphans(root).should be_empty
      site.pages.map(&.url).sort!.should eq ["/", "/a/b/", "/c/d/", "/p/", "/q/", "/x/f.html"]
    end

    it "never writes outside itself" do
      {"url: /../x/", "aliases: [../x]", "slug: .."}.each do |line|
        expect_raises(Sage::Error, /must not contain/) { build_site("escape", {"content/a.md" => "---\n#{line}\n---\n"}) }
      end
      output = build_site("dots", {"content/a.md" => "---\ntags: ['..', '.']\n---\n", "layouts/list.html.j2" => "{{ page.url }}"})
      File.read(File.join(output, "index.html")).should eq "/"
      File.read(File.join(output, "tags/2e2e/index.html")).should eq "/tags/2e2e/"
    end

    it "rewrites a file that differs only near its end" do
      root = make_site("same", {"static/big.txt" => "x" * 200_000 + "a", "static/empty.txt" => ""})
      output = Sage::Builder.build(root, log: IO::Memory.new).config.output_dir
      log = IO::Memory.new
      File.write(File.join(root, "static/big.txt"), "x" * 200_000 + "b")
      Sage::Builder.build(root, log: log)
      log.to_s.should contain "1 written, 2 unchanged"
      File.read(File.join(output, "big.txt"))[-2..].should eq "xb"
    end

    it "cleans only once the plan is known to be sound" do
      root = make_site("clean-plan", {"content/a.md" => "a"})
      output = Sage::Builder.build(root, log: IO::Memory.new).config.output_dir
      File.write(File.join(root, "content/b.md"), "---\naliases: [/a/]\n---\nb")
      expect_raises(Sage::Error, /output collision/) { Sage::Builder.build(root, clean: true, log: IO::Memory.new) }
      File.exists?(File.join(output, "a/index.html")).should be_true
    end

    it "builds a site whose path contains glob characters" do
      output = build_site("glob[1]{a}", {
        "layouts/page.html.j2" => "P {{ site.data.d.k }} {{ content }}", "content/a.md" => "a",
        "data/d.yml" => "k: v", "static/css/a.css" => "a{}", "static/.well-known/x" => "x", "static/_private/y" => "y",
      })
      File.read(File.join(output, "a/index.html")).should eq "P v <p>a</p>\n"
      File.exists?(File.join(output, "css/a.css")).should be_true
      File.exists?(File.join(output, ".well-known/x")).should be_true
      File.exists?(File.join(output, "_private/y")).should be_false
    end
  end

  describe "templates" do
    it "reports a missing include and a missing argument as build errors" do
      expect_raises(Sage::Error, /list\.html\.j2.*nope/m) { build_site("include", {"layouts/list.html.j2" => %({% include "nope" %})}) }
      expect_raises(Sage::Error, /site\.page: argument 1 is missing/) { build_site("args", {"layouts/list.html.j2" => "{{ site.page() }}"}) }
    end

    it "keeps lists in the store apart from the ones they were set from" do
      output = build_site("store", {
        "content/l.md.j2"      => %(---\nitems: [a]\n---\n{{ page.store.set("l", page.params.items) }}{{ page.store.append("l", "b") }}),
        "layouts/page.html.j2" => %({{ page.store.get("l") | join(",") }} {{ page.params.items | join(",") }}),
      })
      File.read(File.join(output, "l/index.html")).should eq "a,b a"
    end

    it "formats quoted dates, and sorts missing values last in either direction" do
      page = ->(front : String) { "---\n#{front}\n---\n" }
      output = build_site("sort", {
        "content/a.md" => page.call("date: '2024-01-02'\nk: b"), "content/b.md" => page.call("date: 2024-03-04\nk: A"),
        "content/c.md" => page.call("title: C"), "content/d.md" => page.call("k: c"),
        "layouts/list.html.j2" => %({% for r in [false, true] %}{% for p in page.pages | sort(attribute="k", reverse=r) %}{{ p.title }}{% endfor %} {% endfor %}) +
                                  %({% for p in page.pages | sort(attribute="date", reverse=true) %}{{ p.title }}{{ p.params.date | date("%m") }}{% endfor %} {{ [3, 1, 2] | sort | join("") }}{{ "x" | date }}),
      })
      File.read(File.join(output, "index.html")).should eq "BADC DABC B03A01CD 123"
    end

    it "names the file when text is not UTF-8" do
      root = make_site("utf8", {"content/a.md" => ""})
      File.write(File.join(root, "content/a.md"), "caf\xE9 *x*".to_slice)
      expect_raises(Sage::Error, /a\.md: not valid UTF-8/) { Sage::Builder.build(root, log: IO::Memory.new) }
    end

    it "leaves urls that are already absolute alone in absurl" do
      output = build_site("absurl", {
        "config.yml"           => "base_url: https://e.test\n",
        "layouts/list.html.j2" => %({% for u in ["/x", "https://o.test/y", "//cdn.test/z", "mailto:a@b.test"] %}{{ u | absurl }} {% endfor %}),
      })
      File.read(File.join(output, "index.html")).should eq "https://e.test/x https://o.test/y //cdn.test/z mailto:a@b.test "
    end

    it "lets shortcode files use the extra filters while they load" do
      output = build_site("shortcodes", {
        "layouts/shortcodes.j2" => %({% set s = "A b" | slugify %}{% macro m() %}m{% endmacro %}), "layouts/list.html.j2" => "{{ m() }}",
      })
      File.read(File.join(output, "index.html")).should eq "m"
    end
  end

  describe "example site" do
    site = Sage::Builder.build(EXAMPLE, clean: true, log: IO::Memory.new)
    outdir = site.config.output_dir

    it "produces the expected files" do
      %w[
        index.html index.xml about/index.html blog/index.html blog/index.xml
        2026/09/hello-world/index.html 2026/09/hello-world/index.xml 2026/09/hello-world/img/diagram.svg
        2026/09/hello-world/notes.txt 2026/09/second-post/index.html docs/index.html docs/guide/index.html
        tags/index.html tags/crystal/index.html tags/intro/index.html categories/news/index.html
        sitemap.xml css/style.css blog/page/2/index.html 2023/07/unix-history/index.html unix-history/index.html css/highlight.css
      ].each { |f| File.exists?(File.join(outdir, f)).should be_true }
      File.exists?(File.join(outdir, "blog/draft/index.html")).should be_false
    end

    it "emits the dark highlighting theme under prefers-color-scheme" do
      css = File.read(File.join(outdir, "css/highlight.css"))
      css.should contain "@media (prefers-color-scheme: dark) {"
      css.should contain Sage::Processors::Markdown.css("github-dark")
    end

    it "uses section layouts and processes .md.j2 before markdown" do
      File.read(File.join(outdir, "2026/09/hello-world/index.html")).should contain "<title>Blog: Hello, World</title>"
      File.read(File.join(outdir, "2026/09/second-post/index.html")).should contain "<strong>Example Site</strong>"
    end

    it "renders the converted Hugo article with its automatic links, toc and series box" do
      html = File.read(File.join(outdir, "2023/07/unix-history/index.html"))
      html.should_not contain "{{"
      html.scan(/<h[2-6] id=/).size.should eq 37
      html.should contain "<h2>Automatic Links</h2>"
      html.should contain %(<a href="/2023/08/unix-philosophy/">Unix philosophy</a>)
      html.should contain "(this article)"
      html.should contain %(<a href="#introduction">Introduction</a>)
      File.read(File.join(outdir, "2023/08/unix-philosophy/index.html")).should contain "understand Unix<br>are condemned"
    end

    it "gives feeds the html content of child pages" do
      File.read(File.join(outdir, "blog/index.xml")).should contain "&lt;p&gt;"
      File.read(File.join(outdir, "sitemap.xml")).should contain "https://example.com/2026/09/hello-world/"
    end
  end
  describe "minima theme example site" do
    site = Sage::Builder.build(MINIMA, clean: true, log: IO::Memory.new)
    outdir = site.config.output_dir

    it "produces the expected files" do
      %w[index.html index.xml index.json 404.html about/index.html search/index.html
        posts/index.html posts/unix-history/index.html posts/unix-philosophy/index.html unix-history/index.html
        tags/index.html tags/unix/index.html series/index.html series/unix/index.html
        css/minima.css js/minima.js js/search.js js/fuse.basic.min.js img/link-external.svg
      ].each { |f| File.exists?(File.join(outdir, f)).should be_true }
      File.exists?(File.join(outdir, "404/index.html")).should be_false
    end

    it "renders the home page with posts grouped by series" do
      html = File.read(File.join(outdir, "index.html"))
      html.should contain "<h3 class=\"mt-6 mb-0 text-2xl font-semibold\">Unix</h3>"
      html.should contain "<p>Unix history and philosophy</p>"
      html.should contain %(<a class="text-lg font-bold" href="/posts/unix-history/">)
      html.should contain %(window.minima = {)
      html.should contain %("theme":"light")
    end

    it "renders an article with toc, series box, links box and highlighted code" do
      html = File.read(File.join(outdir, "posts/unix-history/index.html"))
      html.should contain "<h2>Table of Contents</h2>"
      html.should contain "Article Collection"
      html.should contain "(this article)"
      html.should contain "<h2>Links</h2>"
      html.should contain %(href="/tags/unix/">#unix</a>)
      File.read(File.join(outdir, "posts/unix-philosophy/index.html")).should contain %(<span class="hl-)
    end

    it "numbers citations in order of first use and lists only the cited sources" do
      html = File.read(File.join(outdir, "citations/index.html"))
      html.should contain %(first use <a href="#ref-1">[1]</a>, not the order of the list <a href="#ref-2">[2]</a>.)
      html.should contain %(keeps its number <a href="#ref-1">[1]</a>.)
      html.should contain %(<div id="ref-1"><p>[1] A. Author.)
      html.should contain %(<div id="ref-2"><p>[2] B. Author, <em>Second Source</em>.)
      html.should_not contain "Never Cited"
    end

    it "fails the build on error(), which cite() uses for an unknown key" do
      env = Sage::TemplateEnv.build(site)
      expect_raises(Crinja::RuntimeError, "boom") { env.from_string(%({{ error("boom") }})).render }
      env.from_string(%(ok{{ error("") }})).render.should eq "ok"
    end

    it "writes a valid search index and feeds" do
      docs = JSON.parse(File.read(File.join(outdir, "index.json"))).as_a
      docs.map(&.["title"].as_s).sort!.should eq ["About", "Citations", "History of Unix, BSD, GNU, and Linux", "The Unix Philosophy"]
      docs.find! { |d| d["title"] == "The Unix Philosophy" }["content"].as_s.should contain "Henry Spencer"
      xml = File.read(File.join(outdir, "index.xml"))
      xml.should contain "<title>Minima Example</title>"
      xml.should contain "<pubDate>Tue, 01 Aug 2023"
      File.read(File.join(outdir, "series/unix/index.xml")).should contain "on Minima Example</title>"
    end

    it "uses file-style urls and search options" do
      File.read(File.join(outdir, "404.html")).should contain "404 Not Found"
      File.read(File.join(outdir, "search/index.html")).should contain "data-options="
    end
  end
end
