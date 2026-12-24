require "./spec_helper"

private def move(rel : String, text : String, base = "/repo/", outputs = ["index.html"]) : String
  String.new(Sage::Subpath.new(base, outputs.to_set).call(rel, text.to_slice))
end

describe Sage::Subpath do
  it "adds the path to root-relative urls in attributes, however they are written" do
    move("a.html", %(<a class=x href="/a/?q=1&amp;r#f">/a/</a><a href='/'>h</a><a\n href = /b/>b</a><IMG SRC="/i.png"/><use xlink:href="/s.svg#x"/>))
      .should eq %(<a class=x href="/repo/a/?q=1&amp;r#f">/a/</a><a href='/repo/'>h</a><a\n href = /repo/b/>b</a><IMG SRC="/repo/i.png"/><use xlink:href="/repo/s.svg#x"/>)
    move("a.html", %(<form action="/f"><button formaction="/g"><video poster="/p.jpg"><object data="/o"></object><p data="/no">))
      .should eq %(<form action="/repo/f"><button formaction="/repo/g"><video poster="/repo/p.jpg"><object data="/repo/o"></object><p data="/no">)
  end

  it "leaves every other url alone" do
    same = %(<a href="//cdn.test/x"></a><a href="https://e.test/a"></a><a href="b/"></a><a href="#x"></a><a href=""></a><a href="mailto:a@b.c"></a><a href="../c">)
    move("a.html", same).should eq same
  end

  it "is not misled by text that looks like an attribute or a tag" do
    same = %(<!-- <a href="/x"> --><p title="a > b href='/x' ">href="/x" 1 < 2</p><code>&lt;a href=&quot;/x&quot;&gt;</code>) +
           %(<textarea><a href="/x"></textarea><i data-href="/x" content="/x"></i><meta name="description" content="/etc is; url=/x">)
    move("a.html", same).should eq same
    # As in browsers, a stray quote does not swallow what follows.
    move("a.html", %(<p it's><a href="/a">a</a>)).should eq %(<p it's><a href="/repo/a">a</a>)
  end

  it "leaves scripts alone, but not where they are loaded from" do
    move("a.html", %(<script src="/a.js">x = '<a href="/x">'</script><script>fetch("/y")</script><a href="/z">))
      .should eq %(<script src="/repo/a.js">x = '<a href="/x">'</script><script>fetch("/y")</script><a href="/repo/z">)
  end

  it "handles srcset, styles and redirects" do
    move("a.html", %(<img srcset="/a.png 1x, /b,c.png 2x,/d.png 3x, //e.test/f 4x, data:image/jpeg;base64,/9j/4 5x, /g.png">))
      .should eq %(<img srcset="/repo/a.png 1x, /repo/b,c.png 2x,/repo/d.png 3x, //e.test/f 4x, data:image/jpeg;base64,/9j/4 5x, /repo/g.png">)
    move("a.html", %(<style>a { background: url(/a.png) }</style><p style="background: url(&quot;/b.png&quot;)"><p style="background:url('/c.png')">))
      .should eq %(<style>a { background: url(/repo/a.png) }</style><p style="background: url(&quot;/repo/b.png&quot;)"><p style="background:url('/repo/c.png')">)
    move("a.html", %(<meta http-equiv="refresh" content="0; url=/new/">)).should eq %(<meta http-equiv="refresh" content="0; url=/repo/new/">)
    move("a.css", %(@import "/x.css"; a { b: url("/a.png"), url( '/b.png' ), url(c.png), url(//d.test/e), url(data:x,/y) }))
      .should eq %(@import "/repo/x.css"; a { b: url("/repo/a.png"), url( '/repo/b.png' ), url(c.png), url(//d.test/e), url(data:x,/y) })
  end

  it "handles html inside feeds, escaped or as CDATA" do
    move("a.xml", %(<atom:link href="/f.xml"/><d>&lt;a title=&quot;&amp;gt;&quot; href=&quot;/a&quot;&gt;/a&lt;/a&gt; &lt;b&gt;</d><d><![CDATA[<img src="/i.png">]]></d>))
      .should eq %(<atom:link href="/repo/f.xml"/><d>&lt;a title=&quot;&amp;gt;&quot; href=&quot;/repo/a&quot;&gt;/a&lt;/a&gt; &lt;b&gt;</d><d><![CDATA[<img src="/repo/i.png">]]></d>)
    same = %(<d>&lt;code&gt;&amp;lt;a href=&amp;quot;/x&amp;quot;&amp;gt;&lt;/code&gt;</d>)
    move("a.xml", same).should eq same
  end

  it "leaves other formats alone" do
    ["a.js", "a.json", "a.txt"].each { |rel| move(rel, %(<a href="/x">)).should eq %(<a href="/x">) }
  end

  it "does not add the path twice, nor confuse it with a section of that name" do
    outputs = ["index.html", "about/index.html", "a b.txt", "blog/index.html", "blog/post/index.html"]
    links = ->(base : String, urls : Array(String)) { urls.map { |u| move("a.html", %(<a href="#{u}">), base, outputs)[9..-3] } }
    links.call("/repo/", ["/repo/about/", "/repo/about#x", "/repo/a%20b.txt", "/repo/", "/repo", "/repo/nope", "/repository/"])
      .should eq ["/repo/about/", "/repo/about#x", "/repo/a%20b.txt", "/repo/", "/repo", "/repo/repo/nope", "/repo/repository/"]
    links.call("/blog/", ["/blog/", "/blog/post/", "/blog/about/", "/about/", "/"])
      .should eq ["/blog/blog/", "/blog/blog/post/", "/blog/about/", "/blog/about/", "/blog/"]
  end

  it "keeps the bytes of a file that is not UTF-8" do
    bytes = "<p>caf\xE9 \x80</p><a href=\"/x\">".to_slice
    Sage::Subpath.new("/repo/", Set(String).new).call("a.html", bytes).should eq "<p>caf\xE9 \x80</p><a href=\"/repo/x\">".to_slice
  end

  it "takes large scripts and data urls" do
    big = "x < y; " * 500_000
    move("a.html", %(<script>#{big}</script><img src="data:,#{big}"><a href="/x">)).should end_with %(<a href="/repo/x">)
  end

  it "moves a whole site, whose own view of its urls stays the same" do
    files = {
      "content/a.md"         => "---\naliases: [/old/]\n---\n[b](/b/) ![i](/i.png)",
      "content/b.md"         => "---\ntags: [t]\n---\nb",
      "static/css/m.css"     => "a { b: url(/i.png) }",
      "static/raw.html"      => %(<a href="/a/">a</a>),
      "layouts/page.html.j2" => %({{ content }}<a href="{{ page.url }}">{{ page.url }}</a><link href="{{ page.permalink }}"><script>b = "{{ site.base_path }}"</script>{% for l in page.links %}{{ l.url }} {% endfor %}),
      "layouts/page.json.j2" => "{{ page.url | json }}",
      "layouts/page.xml.j2"  => "<d>{{ page.content | forceescape }}</d><l>{{ page.permalink }}</l>",
      "layouts/list.html.j2" => %({% for p in page.pages %}<a href="{{ p.url }}">{% endfor %}),
    }
    output = build_site("subpath", files, base_url: "https://me.test/repo")
    read = ->(rel : String) { File.read(File.join(output, rel)) }
    read.call("a/index.html").should eq %(<p><a href="/repo/b/">b</a> <img src="/repo/i.png" alt="i" /></p>\n<a href="/repo/a/">/a/</a><link href="https://me.test/repo/a/"><script>b = "/repo/"</script>/b/ )
    read.call("a/index.json").should eq %("/a/")
    read.call("a/index.xml").should contain %(&lt;a href=&quot;/repo/b/&quot;&gt;)
    read.call("a/index.xml").should contain "<l>https://me.test/repo/a/</l>"
    read.call("tags/index.html").should eq %(<a href="/repo/tags/t/">)
    read.call("css/m.css").should eq "a { b: url(/repo/i.png) }"
    read.call("raw.html").should eq %(<a href="/repo/a/">a</a>)
    read.call("old/index.html").should contain %(url=/repo/a/")
    read.call("old/index.html").should contain %(<a href="/repo/a/">)

    # The path alone will do, and at the root nothing changes.
    output = build_site("subpath", files, base_url: "/repo/")
    read.call("a/index.html").should contain %(<link href="/repo/a/">)
    output = build_site("subpath", files, base_url: "https://me.test")
    read.call("a/index.html").should start_with %(<p><a href="/b/">b</a>)
    read.call("raw.html").should eq %(<a href="/a/">a</a>)
  end

  it "takes the path from any form of base_url" do
    config = Sage::Config.new(".")
    {"https://e.test" => "/", "https://e.test//a//b" => "/a/b/", "/a" => "/a/", "//e.test/a/" => "/a/", "e.test/a/" => "/",
     "https://e.test/~me/a b\"/" => "/~me/a%20b%22/", "http://localhost:1313/" => "/"}.each do |url, path|
      config.base_url = url
      config.base_path.should eq path
    end
  end
end
