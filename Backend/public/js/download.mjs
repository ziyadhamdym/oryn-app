async function hydrateReleaseMetadata() {
  const versionPill = document.getElementById('versionPill');
  const sizePill = document.getElementById('sizePill');
  const notesEl = document.getElementById('releaseNotesText');
  const shaEl = document.getElementById('shaReadout');

  try {
    const res = await fetch('/v1/releases/latest', { cache: 'no-store' });
    if (!res.ok) return;
    const manifest = await res.json();
    if (manifest.version && versionPill) {
      versionPill.textContent = `v${manifest.version} (Build ${manifest.buildNumber || 1})`;
    }
    if (manifest.dmgSizeBytes || manifest.fileSizeBytes) {
      const bytes = Number(manifest.dmgSizeBytes || manifest.fileSizeBytes);
      if (bytes > 0 && sizePill) {
        const mb = (bytes / (1024 * 1024)).toFixed(1);
        sizePill.textContent = `${mb} MB • macOS ${manifest.minimumSystemVersion || '26.0'}+`;
      }
    }
    if (manifest.releaseNotes && notesEl) {
      notesEl.textContent = manifest.releaseNotes;
    }
    if (manifest.dmgSha256 || manifest.sha256) {
      shaEl.textContent = `SHA-256: ${manifest.dmgSha256 || manifest.sha256}`;
    }
  } catch {
    // Keep static defaults if offline
  }
}

document.getElementById('copyDownloadUrlBtn')?.addEventListener('click', async (e) => {
  const btn = e.currentTarget;
  try {
    await navigator.clipboard.writeText(window.location.origin + '/download');
    const prev = btn.textContent;
    btn.textContent = 'Copied Link!';
    setTimeout(() => { btn.textContent = prev; }, 2000);
  } catch {}
});

document.getElementById('copyCmdBtn')?.addEventListener('click', async (e) => {
  const btn = e.currentTarget;
  const cmd = document.getElementById('quarantineCmd')?.textContent || '';
  try {
    await navigator.clipboard.writeText(cmd);
    const prev = btn.textContent;
    btn.textContent = 'Copied!';
    setTimeout(() => { btn.textContent = prev; }, 2000);
  } catch {}
});

hydrateReleaseMetadata();
