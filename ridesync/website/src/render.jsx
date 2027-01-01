// Turns a page into HTML text during the build, with its title and the picture that
// chat apps show for a shared link. Used by scripts/build.js.

import { renderToString, renderToStaticMarkup } from "react-dom/server";
import { App } from "./App";
import { pages, origin, analyticsEnabled } from "./site";
import { signupOrigin } from "./release";

export { pages, origin, analyticsEnabled, signupOrigin };

export function render(path) {
  const { title, description } = pages[path];
  const preview = origin + "/og-image.png";
  const alt = "RideSync. Ride together. Listen in sync. Motorcyclists on a mountain pass.";
  const head = renderToStaticMarkup(<>
    <title>{title}</title>
    <meta name="description" content={description} />
    {path === "/404.html" ? <meta name="robots" content="noindex" /> : <link rel="canonical" href={origin + path} />}
    <meta property="og:type" content="website" />
    <meta property="og:site_name" content="RideSync" />
    <meta property="og:title" content={title} />
    <meta property="og:description" content={description} />
    <meta property="og:url" content={origin + path} />
    <meta property="og:image" content={preview} />
    <meta property="og:image:width" content="1200" />
    <meta property="og:image:height" content="630" />
    <meta property="og:image:alt" content={alt} />
    <meta name="twitter:card" content="summary_large_image" />
    <meta name="twitter:title" content={title} />
    <meta name="twitter:description" content={description} />
    <meta name="twitter:image" content={preview} />
    <meta name="twitter:image:alt" content={alt} />
  </>);
  return { head, body: renderToString(<App path={path} />) };
}
