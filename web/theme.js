// Resolve the theme before first paint so there is no light/dark flash:
// a saved manual choice wins, otherwise follow the OS preference.
(function () {
  var saved = localStorage.getItem("claudeview-theme");
  var dark = saved ? saved === "dark"
                   : matchMedia("(prefers-color-scheme: dark)").matches;
  document.documentElement.setAttribute("data-theme", dark ? "dark" : "light");
})();
