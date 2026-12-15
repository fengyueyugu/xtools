'use strict';
const strip = document.getElementById('strip');
const swatches = Array.from({length:5}, () => {
  const b = document.createElement('button');
  b.setAttribute('aria-pressed','false');
  b.onclick = () => b.setAttribute('aria-pressed',String(b.getAttribute('aria-pressed') !== 'true'));
  strip.append(b);
  return b;
});
function paint(initial) {
  const rgb = initial ? ['#293248','#426762','#e29957','#f2bd92','#eedfcc'] : null;
  swatches.forEach((b,i) => {
    if (b.getAttribute('aria-pressed') === 'true') return;
    const color = rgb ? rgb[i] : '#' + Math.floor(Math.random()*16777216).toString(16).padStart(6,'0');
    const block = document.createElement('i');
    block.style.backgroundColor = color;
    b.replaceChildren(block, color.toUpperCase());
  });
}
document.getElementById('refresh').onclick = () => paint(false);
paint(true);
