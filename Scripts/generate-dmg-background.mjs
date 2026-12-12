import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const sharp = require(path.resolve("Backend/node_modules/sharp"));

const outPath = process.argv[2] || "dist/dmg-background.png";
fs.mkdirSync(path.dirname(outPath), { recursive: true });

// 720 x 460 logical points rendered at 2x (1440 x 920) for crisp Retina Finder display
const svg = `
<svg xmlns="http://www.w3.org/2000/svg" width="1440" height="920" viewBox="0 0 1440 920">
  <defs>
    <linearGradient id="bg" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#0A0D14"/>
      <stop offset="50%" stop-color="#101522"/>
      <stop offset="100%" stop-color="#0B0F19"/>
    </linearGradient>
    <radialGradient id="glowLeft" cx="27%" cy="55%" r="36%">
      <stop offset="0%" stop-color="#2979FF" stop-opacity="0.22"/>
      <stop offset="100%" stop-color="#2979FF" stop-opacity="0"/>
    </radialGradient>
    <radialGradient id="glowRight" cx="73%" cy="55%" r="36%">
      <stop offset="0%" stop-color="#29C770" stop-opacity="0.14"/>
      <stop offset="100%" stop-color="#29C770" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="cardStroke" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#FFFFFF" stop-opacity="0.20"/>
      <stop offset="100%" stop-color="#FFFFFF" stop-opacity="0.05"/>
    </linearGradient>
    <linearGradient id="arrowGrad" x1="0%" y1="0%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="#3B82F6" stop-opacity="0.45"/>
      <stop offset="50%" stop-color="#60A5FA" stop-opacity="0.95"/>
      <stop offset="100%" stop-color="#34D399" stop-opacity="0.95"/>
    </linearGradient>
  </defs>

  <!-- Base background -->
  <rect width="1440" height="920" fill="url(#bg)"/>
  <rect width="1440" height="920" fill="url(#glowLeft)"/>
  <rect width="1440" height="920" fill="url(#glowRight)"/>

  <!-- Subtle dot grid -->
  <pattern id="dots" width="40" height="40" patternUnits="userSpaceOnUse">
    <circle cx="20" cy="20" r="1.4" fill="#FFFFFF" fill-opacity="0.06"/>
  </pattern>
  <rect width="1440" height="920" fill="url(#dots)"/>

  <!-- Header -->
  <text x="720" y="128" text-anchor="middle"
        font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'Helvetica Neue', sans-serif"
        font-size="48" font-weight="700" fill="#F8FAFC" letter-spacing="-0.8">
    Install Oryn
  </text>
  <text x="720" y="182" text-anchor="middle"
        font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', sans-serif"
        font-size="24" font-weight="400" fill="#94A3B8">
    Drag Oryn into your Applications folder to get started
  </text>

  <!-- Left drop pedestal (aligned around 390, 510 -> logical 195, 255) -->
  <rect x="220" y="330" width="340" height="360" rx="44"
        fill="#FFFFFF" fill-opacity="0.035"
        stroke="url(#cardStroke)" stroke-width="2"/>

  <!-- Right drop pedestal (aligned around 1050, 510 -> logical 525, 255) -->
  <rect x="880" y="330" width="340" height="360" rx="44"
        fill="#FFFFFF" fill-opacity="0.035"
        stroke="url(#cardStroke)" stroke-width="2" stroke-dasharray="10 8"/>

  <!-- Directional arrow between pedestals -->
  <line x1="600" y1="500" x2="824" y2="500"
        stroke="url(#arrowGrad)" stroke-width="6" stroke-linecap="round"/>
  <path d="M 804 478 L 836 500 L 804 522"
        fill="none" stroke="#34D399" stroke-width="6" stroke-linecap="round" stroke-linejoin="round"/>
  <text x="720" y="556" text-anchor="middle"
        font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', sans-serif"
        font-size="20" font-weight="500" fill="#94A3B8">
    Drag to install
  </text>

  <!-- Footer -->
  <text x="720" y="846" text-anchor="middle"
        font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', sans-serif"
        font-size="20" font-weight="500" fill="#64748B">
    Oryn for macOS  ·  Local-First Screen Studio
  </text>
</svg>
`;

await sharp(Buffer.from(svg))
  .png({ compressionLevel: 9 })
  .withMetadata({ density: 144 })
  .toFile(outPath);

console.log(`Generated DMG background at ${outPath}`);
