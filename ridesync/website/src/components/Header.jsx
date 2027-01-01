// The bar at the top: logo, menu and download button. Used by App.jsx.

import { useEffect, useRef, useState } from "react";
import { Menu, X } from "lucide-react";
import { Brand } from "./Brand";
import { DownloadButton } from "./Download";
import "../styles/header.css";

const links = [
  { id: "features", name: "Features" },
  { id: "screens", name: "In the app" },
  { id: "how-it-works", name: "How it works" },
  { id: "faq", name: "FAQ" },
];

export function Header({ home }) {
  const [expanded, setExpanded] = useState(false);
  const [solid, setSolid] = useState(false);
  const [active, setActive] = useState(null);
  const header = useRef(null);
  const toggle = useRef(null);

  useEffect(() => {
    if (!expanded) return;
    function dismissOutside(event) {
      if (!header.current.contains(event.target)) setExpanded(false);
    }
    document.addEventListener("pointerdown", dismissOutside);
    return () => document.removeEventListener("pointerdown", dismissOutside);
  }, [expanded]);

  useEffect(() => {
    if (!home) return;
    const sections = links.map(({ id }) => document.getElementById(id));
    function updateHeader() {
      setSolid(window.scrollY > 20);
      const boundary = header.current.offsetHeight + 12;
      const current = sections.findLast((section) => section.getBoundingClientRect().top <= boundary);
      const atBottom = window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 2;
      setActive(atBottom ? "faq" : current?.id ?? null);
    }
    let frame;
    function onScroll() {
      if (!frame) frame = requestAnimationFrame(() => { frame = null; updateHeader(); });
    }
    updateHeader();
    window.addEventListener("scroll", onScroll, { passive: true });
    window.addEventListener("resize", updateHeader);
    return () => {
      cancelAnimationFrame(frame);
      window.removeEventListener("scroll", onScroll);
      window.removeEventListener("resize", updateHeader);
    };
  }, [home]);

  function dismissMenu(event) {
    if (expanded && event.key === "Escape") {
      setExpanded(false);
      toggle.current.focus();
    }
  }

  return (
    <header
      ref={header}
      className={`site-header ${!home || solid || expanded ? "is-solid" : ""}`}
      onKeyDown={dismissMenu}
      onBlur={(event) => {
        if (!event.currentTarget.contains(event.relatedTarget)) setExpanded(false);
      }}
    >
      <div
        className="container header-inner"
        onClick={(event) => {
          if (event.target.closest("a, [aria-haspopup='dialog']")) setExpanded(false);
        }}
      >
        <Brand />
        <button
          className="menu-toggle" type="button" ref={toggle}
          aria-controls="navigation" aria-expanded={expanded}
          aria-label={expanded ? "Close menu" : "Open menu"}
          onClick={() => setExpanded(!expanded)}
        >
          {expanded ? <X /> : <Menu />}
        </button>
        <nav className="navigation" id="navigation" aria-label="Main" data-open={expanded}>
          {links.map(({ id, name }) => (
            <a key={id} href={`/#${id}`} aria-current={active === id ? "location" : undefined}>
              {name}
            </a>
          ))}
        </nav>
        <DownloadButton compact />
      </div>
    </header>
  );
}
