// A window with the same fields as the browser page, for run_correction_learning.py.
const { app, BrowserWindow } = require('electron')
const path = require('path')

app.whenReady().then(() => {
  const window = new BrowserWindow({ width: 760, height: 520 })
  window.loadFile(path.join(__dirname, '..', 'correction_fields.html'))
})
app.on('window-all-closed', () => app.quit())
