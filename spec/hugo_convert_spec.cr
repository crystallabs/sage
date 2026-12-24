require "./spec_helper"

describe Sage::HugoConvert do
  it "converts single shortcodes with quoted, bare and named arguments" do
    Sage::HugoConvert.convert(%(a {{< L "https://x" "t" >}} b {{<L https://y Y>}} c {{% fig src="a.png" alt='it"s' %}}))
      .should eq %(a {{ L("https://x", "t") }} b {{ L("https://y", "Y") }} c {{ fig(src="a.png", alt="it\\"s") }})
  end

  it "converts paired shortcodes into call blocks" do
    Sage::HugoConvert.convert("x {{< bq cite=\"me\" >}}\nline\n{{< /bq >}} y")
      .should eq "x {% call bq(cite=\"me\") %}\nline\n{% endcall %} y"
  end

  it "converts calls nested in a paired shortcode" do
    Sage::HugoConvert.convert(%({{< bq >}}é {{< L "u" >}} {{< bq >}}in{{< /bq >}} {{< L "v" >}}{{< /bq >}} {{< L "w" >}}))
      .should eq %({% call bq() %}é {{ L("u") }} {% call bq() %}in{% endcall %} {{ L("v") }}{% endcall %} {{ L("w") }})
    expect_raises(Sage::Error, /unmatched/) { Sage::HugoConvert.convert("{{< a >}}{{< b >}}{{< /a >}}{{< /b >}}") }
  end

  it "converts names with dashes, self-closing calls and escaped quotes" do
    Sage::HugoConvert.convert(%({{< my-code data-x="1-2" >}} {{< fig src="a.png" />}} {{< br />}} {{< L https://y/ >}} {{< L "say \\"hi\\"" 'C:\\d' >}}))
      .should eq %({{ my_code(data_x="1-2") }} {{ fig(src="a.png") }} {{ br() }} {{ L("https://y/") }} {{ L("say \\"hi\\"", "C:\\\\d") }})
  end

  it "converts calls that span lines and raw string arguments" do
    Sage::HugoConvert.convert("{{< fig\n  src=\"a.png\"\n  title=`b \"c\"`\n>}}").should eq %({{ fig(src="a.png", title="b \\"c\\"") }})
  end

  it "protects heading ids and displayed calls from Jinja, also when run again" do
    source = %(# T {#top}\n\n{{</* L "x" */>}} {{%/* /b */%}} {{< L "y" >}}\n)
    converted = Sage::HugoConvert.convert(source)
    converted.should eq %(# T {% raw %}{#top}{% endraw %}\n\n{% raw %}{{< L "x" >}}{% endraw %} {% raw %}{{% /b %}}{% endraw %} {{ L("y") }}\n)
    Sage::HugoConvert.convert(converted).should eq converted
    output = build_site("converted", {"layouts/shortcodes.j2" => "{% macro L(a) %}[{{ a }}]{% endmacro %}", "content/a.md.j2" => converted})
    File.read(File.join(output, "a/index.html")).should eq %(<h1 id="top">T</h1>\n<p>{{&lt; L &quot;x&quot; &gt;}} {{% /b %}} [y]</p>\n)
  end

  it "rejects arguments it cannot read instead of dropping them" do
    expect_raises(Sage::Error, /cannot read shortcode arguments from "'s more"/) { Sage::HugoConvert.convert("{{< L it's more >}}") }
  end

  it "leaves front matter alone" do
    Sage::HugoConvert.convert(%(---\ntitle: "{{< a >}}"\n---\n{{< a >}}\n)).should eq %(---\ntitle: "{{< a >}}"\n---\n{{ a() }}\n)
  end

  it "leaves text without shortcodes alone and rejects stray closers" do
    Sage::HugoConvert.convert("plain {{ jinja }}").should eq "plain {{ jinja }}"
    expect_raises(Sage::Error, /unmatched/) { Sage::HugoConvert.convert("{{< /bq >}}") }
  end

  it "replaces the file when writing" do
    dir = File.expand_path("out/convert", __DIR__)
    FileUtils.rm_rf(dir)
    Dir.mkdir_p(dir)
    path = File.join(dir, "post.md")
    File.write(path, "x {{< L \"u\" >}}")
    Sage::HugoConvert.run([path], write: true)
    File.exists?(path).should be_false
    File.read(path + ".j2").should eq %(x {{ L("u") }})
  end

  it "does not overwrite another file when writing" do
    dir = File.expand_path("out/convert-exists", __DIR__)
    FileUtils.rm_rf(dir)
    Dir.mkdir_p(dir)
    path = File.join(dir, "post.md")
    File.write(path, "new")
    File.write(path + ".j2", "old")
    expect_raises(Sage::Error, /post\.md\.j2 exists/) { Sage::HugoConvert.run([path], write: true) }
    File.read(path).should eq "new"
    File.read(path + ".j2").should eq "old"
  end

  it "handles the whole unix-history article" do
    source = File.read(File.join(EXAMPLE, "hugo-src", "unix-history.md"))
    converted = Sage::HugoConvert.convert(source)
    converted.scan(/\{\{[<%]/).size.should eq 0
    converted.scan(/\{\{ L\(/).size.should eq 545
    converted.scan(/\{\{ R\(/).size.should eq 2
  end
end
