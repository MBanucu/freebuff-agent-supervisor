/**
 * gui/live.js — same-origin patcher that sets text into data-field cells.
 *
 * This script runs in the browser on the served dashboard (gui --serve).
 * It finds all elements with data-field="NAME:FIELD" attributes and fills
 * them with the corresponding live data from the same-origin API.
 *
 * The data-field format is: NAME:FIELD
 *   NAME   = the worktree/session name (validated as [A-Za-z0-9_-]+)
 *   FIELD  = one of: state, idle, phrase, watcher, branch, model,
 *            model_hours, pr, tests
 *
 * "Computes nothing": it only sets text content; no logic, no calculations,
 * no extra fetch beyond what the same-origin page already provides.
 */

(function () {
  'use strict'

  // Map of field names to the API endpoint and JSON key they correspond to.
  // The served page provides /api/sessions (full JSON) and
  // /api/session/<name>/pane (status JSON). We use the /api/sessions endpoint
  // because it is available on the same origin and carries all session data.
  const FIELD_MAP = {
    state:    'session_state',   // from /api/sessions or status --json
    idle:     'idle_seconds',    // from /api/sessions or status --json
    phrase:   'phrase',          // from /api/sessions or status --json
    watcher:  'watcher',         // from /api/sessions or status --json
    branch:   'branch',          // from /api/sessions or status --json
    model:    'model_name',      // from /api/sessions or status --json
    'model_hours': 'model_hours',// from /api/sessions or status --json
    pr:       'pr',              // from /api/sessions or status --json
    tests:    'tests',           // from /api/sessions or status --json
  }

  // Fetch session data from the same-origin API endpoint.
  async function fetchSessions () {
    const resp = await fetch('/api/sessions', {
      credentials: 'include', // cookies (fb_token) are same-origin
    })
    if (!resp.ok) return null
    return resp.json()
  }

  // Find or create the session record for a given name.
  function findSession (records, name) {
    return records.find(r => r.name === name) || null
  }

  // Set the text content of a data-field element, if the new value differs.
  function setField (element, value) {
    if (value == null || value === '') return
    const text = String(value).trim()
    if (text === element.textContent.trim()) return
    element.textContent = text
  }

  // Parse data-field="NAME:FIELD" and return {name, field}.
  function parseDataField (str) {
    const colon = str.indexOf(':')
    if (colon < 0) return null
    return {
      name: str.slice(0, colon),
      field: str.slice(colon + 1),
    }
  }

  // Main: find all data-field elements and fill them.
  async function patch () {
    const records = await fetchSessions()
    if (!records) return

    // Build a map name -> record for fast lookup.
    const byName = {}
    for (const rec of records) {
      byName[rec.name] = rec
    }

    // Find all elements with data-field attribute.
    const elements = document.querySelectorAll('[data-field]')
    for (const el of elements) {
      const parsed = parseDataField(el.getAttribute('data-field'))
      if (!parsed) continue

      const {name, field} = parsed
      const record = byName[name.name]
      if (!record) continue

      const value = record[field]
      if (value == null) continue

      setField(el, value)
    }
  }

  // Run on page load, and also support --watch reloads via MutationObserver.
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', patch)
  } else {
    patch()
  }

  // Support progressive reloads: when the server rewrites the snapshot file
  // (--watch), new data-field cells appear. Observe the DOM for new elements.
  const observer = new MutationObserver(patch)
  observer.observe(document.body, { childList: true, subtree: true })
})()
