// A song's cover, drawn as an SVG picture. Used by SessionPlayer.jsx and SyncDemo.jsx.

import { useId } from "react";

export function SessionCover({ track }) {
  const skyId = useId();
  return (
    <svg className="session-cover" viewBox="0 0 100 100" aria-hidden="true">
      <defs>
        <linearGradient id={skyId} x2="0" y2="1">
          <stop stopColor={track.sky[0]} />
          <stop offset="1" stopColor={track.sky[1]} />
        </linearGradient>
      </defs>
      <path fill={`url(#${skyId})`} d="M0 0h100v100H0z" />
      <circle cx={track.sunX} cy="40" r="22" fill="#fff2ce" />
      <path fill="#151416" opacity=".36" d="M0 34 26 48 34 44 42 47 57 38 73 46 100 26V100H0Z" />
      <path fill="#151416" opacity=".66" d="M0 39 22 51 31 53 49 64 67 49 74 50 86 41 100 37V100H0Z" />
      <path fill="#202023" d="M0 44 23 59 32 62 51 74 69 69 91 53 100 50V100H0Z" />
      <path fill="#101013" d="M0 61 16 64 46 78 61 76 100 61V100H0Z" />
      <path fill={track.sky[1]} d="M45 100C47 89 78 87 53 81Q43 78 56 76Q48 78 55 80C86 87 55 92 57 100Z" />
    </svg>
  );
}
