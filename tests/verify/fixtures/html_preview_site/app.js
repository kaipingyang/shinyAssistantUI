// Synthetic fixture script: reports what loaded and runs commands from the gate.
(function () {
  var report = function (extra) {
    var msg = { type: "aui:fixture", page: location.pathname.split("/").slice(-2).join("/") };
    for (var k in extra) msg[k] = extra[k];
    parent.postMessage(msg, "*");
  };
  var title = document.getElementById("title");
  var mark = document.getElementById("mark");
  var done = function (font) {
    fetch(location.pathname.indexOf("/sub/") >= 0 ? "../.secret" : ".secret").then(function (r) { return r.status; }, function () { return -1; })
      .then(function (status) {
        report({ scriptRan: true, origin: String(self.origin), color: getComputedStyle(title).color,
          img: mark ? mark.naturalWidth : null, font: font, secretStatus: status });
      });
  };
  var waitImg = function (then) {
    if (!mark || mark.complete) then(); else { mark.onload = then; mark.onerror = then; }
  };
  window.addEventListener("load", function () {
    waitImg(function () {
      if (!document.fonts || !document.getElementById("fonted")) { done(null); return; }
      document.fonts.load('16px "AuiFixtureFont"').then(function (list) { done(list.length > 0); }, function () { done(false); });
    });
  });
  window.addEventListener("message", function (event) {
    var data = event.data || {};
    if (event.source !== parent) return;
    if (data.type === "aui:reply") { report({ reply: data }); return; }
    if (data.cmd === "nav") document.getElementById("sublink").click();
    if (data.cmd === "insert") parent.postMessage({ type: "aui:insert", id: "i1", text: "FROM_HTML_INSERT" }, "*");
    if (data.cmd === "send") parent.postMessage({ type: "aui:send", id: data.id || "s1", text: "FROM_HTML_SEND" }, "*");
    if (data.cmd === "open") parent.postMessage({ type: "aui:open-file", id: "o1", path: "R/app.R" }, "*");
    if (data.cmd === "open-bad") parent.postMessage({ type: "aui:open-file", id: "o2", path: "../outside.R" }, "*");
    if (data.cmd === "write") parent.postMessage({ type: "aui:write-file", id: "w1", path: "x" }, "*");
  });
})();
