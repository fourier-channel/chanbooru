// Fourier's tours, the part with no DOM (fourier_tour.js draws them), so
// test/javascript runs it under Node: her timing, the sign-in pages' own
// (MAS components/fourier.html): the first bubble after 300ms, then long
// enough to read each before the next.
export const FIRST_BUBBLE_MS = 300;
export const bubbleWait = (text) => Math.min(1800, 450 + (16 * text.length));
