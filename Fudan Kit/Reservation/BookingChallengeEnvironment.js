// Minimal synchronous DOM surface for the booking gateway challenge in JavaScriptCore.
// HTTP requests, authentication, and cookie persistence are owned by Swift.
// The server's original scripts compute the verification cookie.
var window = globalThis;
var self = window;
var top = window;
var parent = window;
var console = { log() {}, warn() {}, error() {} };
var navigator = {
  userAgent: pageUserAgent,
  platform: "MacIntel",
  language: "zh-CN",
  languages: ["zh-CN", "zh"],
  webdriver: false,
  cookieEnabled: true,
};
var location = Object.assign(nativeParseURL(pageURL), {
  reload() {},
  replace() {},
});

function Element(name) {
  this.tagName = name.toUpperCase();
  this.nodeName = this.tagName;
  this.nodeType = 1;
  this.id = "";
  this.innerText = "";
  this.textContent = "";
  this.children = [];
  this.style = {};
  this.attributes = {};
}
Element.prototype.appendChild = function (e) {
  this.children.push(e);
  e.parentNode = this;
  return e;
};
Element.prototype.removeChild = function (e) {
  this.children = this.children.filter((x) => x !== e);
  return e;
};
var document = {
  createElement: (name) => new Element(name),
  head: new Element("head"),
  body: new Element("body"),
  documentElement: new Element("html"),
  location,
  readyState: "loading",
  referrer: "https://ehall.fudan.edu.cn/",
  charset: "UTF-8",
  characterSet: "UTF-8",
  addEventListener() {},
  removeEventListener() {},
};
var cookieValues = Object.assign({}, initialCookies);
var cookieUpdates = [];
Object.defineProperty(document, "cookie", {
  get() {
    return Object.entries(cookieValues)
      .map(([k, v]) => k + "=" + v)
      .join("; ");
  },
  set(v) {
    cookieUpdates.push(String(v));
    const pair = v.split(";")[0];
    const n = pair.indexOf("=");
    const expires = v.match(/expires=([^;]+)/i);
    if (expires && Date.parse(expires[1]) < Date.now())
      delete cookieValues[pair.slice(0, n)];
    else cookieValues[pair.slice(0, n)] = pair.slice(n + 1);
  },
});
var addEventListener = () => {};
var removeEventListener = () => {};
var localStorage = {
  getItem() {
    return null;
  },
  setItem() {},
  removeItem() {},
};
var sessionStorage = {
  getItem() {
    return null;
  },
  setItem() {},
  removeItem() {},
};
var screen = {
  width: 1440,
  height: 900,
  availWidth: 1440,
  availHeight: 875,
  colorDepth: 24,
  pixelDepth: 24,
};
var history = { length: 1 };
var XMLHttpRequest = function () {
  this.readyState = 0;
  this.status = 0;
  this.headers = {};
};
XMLHttpRequest.prototype.open = function (method, url) {
  this.method = method;
  this.url = url;
  this.readyState = 1;
};
XMLHttpRequest.prototype.setRequestHeader = function (name, value) {
  this.headers[name] = value;
};
// Network APIs expose the shape expected by the script, without sending traffic.
XMLHttpRequest.prototype.send = function () {};
XMLHttpRequest.prototype.addEventListener = function () {};
XMLHttpRequest.prototype.removeEventListener = function () {};
XMLHttpRequest.prototype.getResponseHeader = function () {
  return null;
};
XMLHttpRequest.prototype.getAllResponseHeaders = function () {
  return "";
};
XMLHttpRequest.prototype.abort = function () {};
var fetch = function (url, options) {
  return Promise.resolve({
    status: 200,
    headers: {
      get() {
        return null;
      },
    },
    text: () => Promise.resolve(""),
    arrayBuffer: () => Promise.resolve(new ArrayBuffer(0)),
  });
};

Object.defineProperty(Element.prototype, "href", {
  get() {
    return this._url?.href || "";
  },
  set(v) {
    this._url = nativeParseURL(String(v));
  },
});
for (const key of [
  "protocol",
  "host",
  "hostname",
  "port",
  "pathname",
  "search",
  "hash",
  "origin",
])
  Object.defineProperty(Element.prototype, key, {
    get() {
      return this._url?.[key] || "";
    },
  });

document.documentElement.appendChild(document.head);
document.documentElement.appendChild(document.body);
Element.prototype.setAttribute = function (k, v) {
  this.attributes[k] = String(v);
  if (k === "href") this.href = v;
  else this[k] = String(v);
};
Element.prototype.getAttribute = function (k) {
  return this.attributes[k] ?? null;
};
Element.prototype.getElementsByTagName = function (n) {
  let found = [];
  for (const child of this.children) {
    if (n === "*" || child.tagName === n.toUpperCase()) found.push(child);
    found.push(...child.getElementsByTagName(n));
  }
  return found;
};
document.getElementsByTagName = function (n) {
  return this.documentElement.getElementsByTagName(n);
};
document.getElementById = function (id) {
  return this.getElementsByTagName("*").find((x) => x.id === id) || null;
};
document.querySelector = function (selector) {
  if (selector.startsWith("#")) return this.getElementById(selector.slice(1));
  return this.getElementsByTagName(selector)[0] || null;
};
document.URL = location.href;
document.documentURI = location.href;
document.domain = location.hostname;
Object.defineProperty(document, "scripts", {
  get() {
    return document.getElementsByTagName("script");
  },
});
Object.defineProperty(Element.prototype, "parentElement", {
  get() {
    return this.parentNode;
  },
});
Object.defineProperty(Element.prototype, "childNodes", {
  get() {
    return this.children;
  },
});
Object.defineProperty(Element.prototype, "firstChild", {
  get() {
    return this.children[0] || null;
  },
});
Object.defineProperty(Element.prototype, "lastChild", {
  get() {
    return this.children[this.children.length - 1] || null;
  },
});
Element.prototype.remove = function () {
  this.parentNode?.removeChild(this);
};

var name = "";
var innerWidth = 1180,
  innerHeight = 820,
  outerWidth = 1180,
  outerHeight = 848,
  devicePixelRatio = 2;
var clientInformation = navigator;
var performance = {
  timeOrigin: Date.now() - 100,
  now() {
    return Date.now() - this.timeOrigin;
  },
  getEntriesByType() {
    return [];
  },
};
document.visibilityState = "visible";
document.hidden = false;
var Navigator = function () {};
Object.setPrototypeOf(navigator, Navigator.prototype);
Navigator.prototype[Symbol.toStringTag] = "Navigator";
document[Symbol.toStringTag] = "HTMLDocument";
Element.prototype[Symbol.toStringTag] = "HTMLElement";
XMLHttpRequest.prototype[Symbol.toStringTag] = "XMLHttpRequest";
var Request = function (url, options = {}) {
  this.url = String(url);
  Object.assign(this, options);
};
var open = function () {};
var crypto = {
  getRandomValues(array) {
    for (let i = 0; i < array.length; i++)
      array[i] = Math.floor(Math.random() * 256);
    return array;
  },
};
// The verification cookie is produced synchronously; no timers run in this context.
var timerSequence = 0;
var setTimeout = function () {
  return ++timerSequence;
};
var setInterval = setTimeout;
var clearTimeout = function () {};
var clearInterval = clearTimeout;
const nativeFunctions = new WeakMap();
const functionToString = Function.prototype.toString;
function markNative(fn, name) {
  if (typeof fn === "function")
    nativeFunctions.set(fn, "function " + name + "() { [native code] }");
}
Function.prototype.toString = function () {
  return nativeFunctions.get(this) || functionToString.call(this);
};
markNative(Function.prototype.toString, "toString");
for (const name of [
  "XMLHttpRequest",
  "fetch",
  "setTimeout",
  "clearTimeout",
  "setInterval",
  "clearInterval",
  "addEventListener",
  "removeEventListener",
  "open",
  "Request",
  "Navigator",
])
  markNative(window[name], name);
for (const obj of [
  document,
  Element.prototype,
  XMLHttpRequest.prototype,
  performance,
  localStorage,
  sessionStorage,
  crypto,
])
  for (const name of Object.keys(obj))
    if (typeof obj[name] === "function") markNative(obj[name], name);

Object.defineProperty(Element.prototype, "src", {
  get() {
    return this._src || "";
  },
  set(v) {
    this._src = nativeParseURL(String(v)).href;
  },
});
Object.defineProperty(Element.prototype, "innerHTML", {
  get() {
    return this._html || "";
  },
  set(v) {
    this._html = String(v);
    this.children = [];
    if (v.includes("<a")) {
      const a = document.createElement("a");
      a.href = "/";
      this.appendChild(a);
    }
  },
});
var Window = function () {};
var Document = function () {};
var HTMLDocument = function () {};
HTMLDocument.prototype = Object.create(Document.prototype);
Object.setPrototypeOf(document, HTMLDocument.prototype);
var HTMLElement = Element;
window[Symbol.toStringTag] = "Window";
document[Symbol.toStringTag] = "HTMLDocument";
var navigatorValues = {
  ...navigator,
  appName: "Netscape",
  appCodeName: "Mozilla",
  appVersion:
    "5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)",
  vendor: "Apple Computer, Inc.",
  vendorSub: "",
  product: "Gecko",
  productSub: "20030107",
  hardwareConcurrency: 8,
  maxTouchPoints: 0,
  onLine: true,
  pdfViewerEnabled: true,
};
for (const [key, value] of Object.entries(navigatorValues)) {
  delete navigator[key];
  Object.defineProperty(Navigator.prototype, key, {
    get() {
      return value;
    },
    configurable: true,
    enumerable: true,
  });
  markNative(
    Object.getOwnPropertyDescriptor(Navigator.prototype, key).get,
    "get " + key,
  );
}
navigator.javaEnabled = function () {
  return false;
};
navigator.mimeTypes = {
  length: 0,
  item() {
    return null;
  },
  namedItem() {
    return null;
  },
  [Symbol.toStringTag]: "MimeTypeArray",
};
navigator.plugins = {
  length: 0,
  item() {
    return null;
  },
  namedItem() {
    return null;
  },
  refresh() {},
  [Symbol.toStringTag]: "PluginArray",
};
document.compatMode = "CSS1Compat";
document.contentType = "text/html";
document.nodeType = 9;
document.nodeName = "#document";
var CustomEvent = function (type) {
  this.type = type;
};
var Event = function (type) {
  this.type = type;
};

// Populate the actual challenge page's metadata before executing its scripts.
for (const data of pageElements) {
  const element = document.createElement(data.tag);
  for (const [name, value] of Object.entries(data.attributes)) {
    element.setAttribute(name, value);
  }
  document.head.appendChild(element);
}
