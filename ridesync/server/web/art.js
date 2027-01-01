// Draws the covers and the dotted route on the page with code. Used by app.js.

// Original sleeves drawn locally. The palette and ridgeline follow the track.
const prints = [
  ['#f59b54','#ffe4a2','#de7140','#b14e35','#753a30','#442927','#231f20','#171719','#faad55'],
  ['#abc6ae','#f7f1b4','#8ba58a','#65897c','#416a61','#244b47','#183231','#0d2020','#f3d28d'],
  ['#849ebf','#ffe8bf','#697ea1','#50688c','#38496a','#273654','#172237','#0d1624','#f69f72'],
  ['#d4927d','#fff1c2','#bd7464','#995c57','#844847','#582f3c','#35202e','#1f1921','#fac57b'],
];
// "Random" numbers that are the same every time, so a cover always looks the same.
function sequence(seed) {
  return () => ((seed = (1664525 * seed + 1013904223) >>> 0) / 4294967296);
}
export function sleeve(index) {
  const surface = document.createElement('canvas');
  surface.width = 900;
  surface.height = 740;
  const c = surface.getContext('2d', { willReadFrequently: true });
  const r = sequence(287 + index * 913);
  const palette = prints[index % prints.length];
  const [sky, light, haze, far, ridge, forest, rock, ink, stripe] = palette;
  function polygon(points, color) {
    c.beginPath();
    for (const [x, y] of points) c.lineTo(x, y);
    c.closePath();
    c.fillStyle = color;
    c.fill();
  }
  // A rough line between the given points, filled down to the bottom of the picture.
  function mountain(points, noise, color, pines = 0) {
    const line = [];
    for (let n = 1; n < points.length; n++) {
      const [a, b] = points[n - 1], [x, y] = points[n];
      for (let i = a; i < x; i += 3) {
        const t = (i - a) / (x - a);
        const h = b + t * (y - b) + noise * (Math.sin(i * .073) * .55 + Math.sin(i * .24) * .25 + r() - .5);
        line.push([i, h]);
        if (pines && r() > .34) pine(i, h + 4, pines * (.35 + r()), color);
      }
    }
    polygon([...line, [910, 750], [-10, 750]], color);
  }
  function pine(x, y, h, color) {
    c.fillStyle = color;
    c.fillRect(x - h * .016, y - h, h * .032, h);
    for (let i = 0; i < 8; i++) {
      const b = y - h + h * (.27 + i * .095);
      const w = h * (.05 + i * .014) * (.82 + .29 * r());
      polygon([[x, b - h * .27], [x - w, b], [x, b - .04 * h], [x + w, b + .01 * h]], color);
    }
  }
  c.fillStyle = sky;
  c.fillRect(0, 0, 900, 740);
  const sunX = [591, 319, 492, 680][index % 4];
  c.fillStyle = light;
  c.beginPath();
  c.arc(sunX, 219, index % 2 ? 102 : 122, 0, 2 * Math.PI);
  c.fill();
  for (let i = 0; i < 56; i++) {
    const x = r() * 950 - 100, y = 96 + r() * 210;
    c.globalAlpha = .08 + r() * .14;
    polygon([[x, y], [x + 10, y - r() * 5], [x + r() * 210, y - 2], [x + 55, y + 1]], light);
  }
  c.globalAlpha = 1;
  if (index % 2) { c.translate(900, 0); c.scale(-1, 1); }
  mountain([[-10, 236], [120, 207], [271, 290], [371, 242], [437, 265], [556, 225], [623, 266], [745, 175], [924, 222]], 6, haze);
  mountain([[-10, 174], [152, 267], [246, 151], [275, 184], [304, 171], [477, 336], [561, 282], [658, 325], [808, 212], [923, 263]], 8, far);
  polygon([[246, 151], [274, 188], [304, 171], [413, 281], [323, 224], [351, 259], [276, 212], [238, 239], [258, 197], [221, 211]], haze);
  mountain([[-10, 212], [106, 260], [196, 270], [333, 323], [406, 359], [527, 373], [680, 295], [764, 285], [930, 200]], 6, ridge);
  mountain([[-10, 262], [153, 316], [287, 339], [350, 380], [520, 399], [652, 356], [732, 332], [847, 305], [930, 256]], 5, forest, 12);
  mountain([[-10, 330], [69, 312], [217, 388], [411, 428], [554, 441], [708, 389], [820, 340], [930, 332]], 5, rock, 26);
  mountain([[-10, 374], [200, 442], [369, 452], [510, 463], [597, 463], [786, 418], [910, 397]], 3, ink, 15);
  for (let i = 0; i < 130; i++) {
    const x = r() * 900, d = Math.abs(x - 500) / 500;
    if (d > .35) pine(x, 500 + r() * 120, 70 + d * d * r() * 315, ink);
  }
  // A switchback ribbon with a reflective centre line, narrowing into the valley.
  function road(pos, width, color) {
    const left = [], right = [];
    for (let i = 0; i <= 318; i++) {
      const t = i / 318, y = 436 + i, bend = Math.sin(t ** .64 * 11.3 + .62);
      const w = 3 + 305 * t ** 1.94;
      const x = 494 + bend * (53 + 193 * t) + pos * w;
      left.push([x - width * w, y]);
      right.push([x + width * w, y]);
    }
    polygon(left.concat(right.reverse()), color);
  }
  road(0, 1, stripe);
  road(0, .95, rock);
  road(.015, .02, stripe);
  road(-.044, .013, stripe);
  for (const x of [-5, 49, 106, 810, 849, 903]) pine(x, 670, 230 + r() * 235, ink);
  for (let i = 0; i < 6; i++) {
    const x = 260 + 30 * i + r() * 17, y = 82 + r() * 65;
    const s = 6 + r() * 9;
    polygon([[x - s, y - 4], [x - 3, y - 3], [x, y], [x + 4, y - 4], [x + s, y - 6], [x, y + 3]], rock);
  }
  // Makes every pixel a little lighter or darker, like the grain of printed paper.
  const pixels = c.getImageData(0, 0, 900, 740);
  for (let i = 0; i < pixels.data.length; i += 4) {
    const grain = (r() - .5) * 21;
    for (let j = 0; j < 3; j++) pixels.data[i + j] += grain;
  }
  c.putImageData(pixels, 0, 0);
  return surface;
}

export function drawRoute(canvas) {
  const c = canvas.getContext('2d');
  c.lineWidth = 1.6;
  for (let i = -9; i < 15; i++) {
    c.beginPath();
    const offset = i * 18;
    c.moveTo(325 + offset, -30);
    c.bezierCurveTo(694 + offset, 155, 60 + offset, 32, 326 + offset, 247);
    c.bezierCurveTo(422 + offset, 344, 96 + offset, 250, 80 + offset, 380);
    c.strokeStyle = 'rgba(255,255,255,' + Math.max(.01, .105 - .0012 * i * i) + ')';
    c.stroke();
  }
  c.strokeStyle = '#df9a54';
  c.lineWidth = 3;
  c.setLineDash([7, 6]);
  c.beginPath();
  c.moveTo(193, 302);
  c.bezierCurveTo(248, 253, 422, 289, 325, 208);
  c.bezierCurveTo(196, 81, 504, 172, 418, 52);
  c.stroke();
  c.setLineDash([]);
  for (const [x,y] of [[193,302],[418,52]]) {
    c.beginPath(); c.arc(x,y,11,0,Math.PI * 2); c.fillStyle = '#141414'; c.fill(); c.stroke();
    c.beginPath(); c.arc(x,y,4,0,Math.PI * 2); c.fillStyle = '#ffb25f'; c.fill();
  }
}
