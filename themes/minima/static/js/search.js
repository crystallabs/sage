// Client-side search: loads index.json once and queries it with Fuse.js.
// Options come from the input's data-options attribute (params.search.fuse),
// and the path the site is at, which urls in the index lack, from data-base.
(function () {
  var input = document.getElementById("search-input");
  var result = document.getElementById("search-result");
  if (!input || !result) return;
  var fuse = null;
  var base = input.dataset.base || "/";

  fetch(base + "index.json").then(function (r) { return r.json(); }).then(function (docs) {
    fuse = new Fuse(docs, JSON.parse(input.dataset.options || "{}"));
    if (input.value) search();
  });

  function search() {
    if (!fuse) return;
    result.textContent = "";
    fuse.search(input.value.trim()).forEach(function (hit) {
      var link = document.createElement("a");
      link.href = hit.item.url ? base + hit.item.url.replace(/^\//, "") : hit.item.permalink;
      link.textContent = hit.item.title;
      result.appendChild(document.createElement("li")).appendChild(link);
    });
  }

  input.addEventListener("input", search);
})();
