// Runs draw(time, step), both in seconds, on every frame while an element is on
// screen. Nothing off screen is drawn, which keeps the page quick and saves
// battery. Returns a function that stops it.
// Visitors who ask for less motion get one finished picture per size instead:
// step is Infinity, so every easing lands on its final value.
// Used by Landscape.jsx and SyncDemo.jsx.
export function animate(element, draw) {
  if (matchMedia("(prefers-reduced-motion: reduce)").matches) {
    const still = new ResizeObserver(() => draw(0, Infinity));
    still.observe(element);
    return () => still.disconnect();
  }

  let frame;
  let last;
  function tick(now) {
    draw(now / 1000, Math.min((now - (last ?? now)) / 1000, .1));
    last = now;
    frame = requestAnimationFrame(tick);
  }
  const visible = new IntersectionObserver((entries) => {
    cancelAnimationFrame(frame);
    last = undefined;
    if (entries.at(-1).isIntersecting) frame = requestAnimationFrame(tick);
  });
  visible.observe(element);
  return () => {
    visible.disconnect();
    cancelAnimationFrame(frame);
  };
}
