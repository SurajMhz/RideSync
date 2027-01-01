// Start here: the first code that runs in the browser. It puts App.jsx in the page.
// "Hydrate" means: keep the HTML that build.js already made and make it clickable.

import { StrictMode } from "react";
import { createRoot, hydrateRoot } from "react-dom/client";
import "@fontsource-variable/dm-sans";
import "./styles/base.css";
import { App } from "./App";
import { record } from "./analytics";
import { pagePath, pages } from "./site";

const root = document.getElementById("root");
const path = pagePath(location.pathname);
const content = <StrictMode><App path={path} /></StrictMode>;
if (root.hasChildNodes()) hydrateRoot(root, content);
else {
  document.title = pages[path].title;
  createRoot(root).render(content);
}
record("pageview");
