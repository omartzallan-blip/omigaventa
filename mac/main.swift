// Ventana propia de Omigaventa para Mac.
// Copia el programa a ~/Library/Application Support/Omigaventa/programa (ahí también quedan los datos),
// arranca el servidor con el Node que viene adentro de la app y muestra http://localhost:4321.
// Al cerrar la ventana se cierra el programa (el servidor hace su respaldo al salir).
// La compila crear-app-mac.mjs; no hace falta Xcode completo, solo sus herramientas de línea de comandos.
import Cocoa
import WebKit

let PUERTO = 4321
let DIRECCION = URL(string: "http://localhost:\(PUERTO)/")!

// Estas páginas se abren en el navegador de la computadora (así se abre WhatsApp), como en Windows.
func esFuera(_ u: URL) -> Bool {
  let esquema = (u.scheme ?? "").lowercased()
  if ["mailto", "tel", "whatsapp", "sms"].contains(esquema) { return true }
  guard esquema == "http" || esquema == "https" else { return false }
  let h = (u.host ?? "").lowercased()
  return h == "wa.me" || h == "whatsapp.com" || h.hasSuffix(".whatsapp.com") || h == "developer.clip.mx"
}

func versionDe(_ carpeta: URL) -> String? {
  guard let t = try? String(contentsOf: carpeta.appendingPathComponent("version.mjs"), encoding: .utf8),
        let r = t.range(of: "VERSION = '[0-9.]+'", options: .regularExpression) else { return nil }
  return String(t[r]).components(separatedBy: "'")[1]
}

func comparar(_ a: String, _ b: String) -> Int {
  let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
  for i in 0..<max(x.count, y.count) {
    let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
    if p != q { return p < q ? -1 : 1 }
  }
  return 0
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate,
  WKScriptMessageHandler, WKDownloadDelegate {
  var ventana: NSWindow!
  var vista: WKWebView!
  var servidor: Process?
  var saliendo = false
  var cerrarYa = false     // la pantalla de Salir ya terminó (o no hay sesión): se cierra sin preguntar
  var preguntando = false
  var esperando = false
  var reintentos = 0
  var ventanitas: [NSWindow] = []
  var titulos: [NSKeyValueObservation] = []
  var impresion: (NSWindow, WKWebView)?
  var descargas: [ObjectIdentifier: URL] = [:]
  let nombre = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "Omigaventa"
  let multicaja = (Bundle.main.object(forInfoDictionaryKey: "OmigaventaEdicion") as? String) == "multicaja"
  let soporte = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Omigaventa")
  var programa: URL { soporte.appendingPathComponent("programa") }

  func applicationDidFinishLaunching(_ n: Notification) {
    // Al apagar la computadora o cerrar sesión no se pregunta.
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(seApaga(_:)), name: NSWorkspace.willPowerOffNotification, object: nil)
    armarMenu()
    armarVentana()
    do { try prepararPrograma() } catch {
      pintarAviso("No se pudo preparar Omigaventa:<br>\(error.localizedDescription)")
      return
    }
    pintarAviso("Abriendo \(nombre)…")
    responde { ya in
      if !ya { self.arrancarServidor() }
      self.esperarServidor()
    }
  }

  // ───────────── El programa y el servidor ─────────────

  // La primera vez (o si la app trae una versión más nueva) se copian los archivos del programa.
  // Si el programa ya se actualizó solo a una versión más nueva, no se toca.
  func prepararPrograma() throws {
    let fm = FileManager.default
    let origen = Bundle.main.resourceURL!.appendingPathComponent("programa")
    try fm.createDirectory(at: programa, withIntermediateDirectories: true)
    let trae = versionDe(origen) ?? "0"
    if let hay = versionDe(programa), comparar(trae, hay) <= 0 {} else {
      for n in try fm.contentsOfDirectory(atPath: origen.path) {
        let destino = programa.appendingPathComponent(n)
        if fm.fileExists(atPath: destino.path) { try fm.removeItem(at: destino) }
        try fm.copyItem(at: origen.appendingPathComponent(n), to: destino)
      }
    }
    // Igual que el instalador de Windows: la edición multicaja deja anotado edicion.txt.
    let edicion = programa.appendingPathComponent("edicion.txt")
    if multicaja { try "multicaja\n".write(to: edicion, atomically: true, encoding: .utf8) }
    else if fm.fileExists(atPath: edicion.path) { try fm.removeItem(at: edicion) }
  }

  func arrancarServidor() {
    guard let node = Bundle.main.url(forAuxiliaryExecutable: "node") else {
      pintarAviso("Falta una parte de la app. Vuelve a instalar \(nombre).")
      return
    }
    let p = Process()
    p.executableURL = node
    p.arguments = ["arrancar.mjs"]
    p.currentDirectoryURL = programa
    var entorno = ProcessInfo.processInfo.environment
    entorno["OMIGAVENTA_MAC"] = "1"
    p.environment = entorno
    let registro = soporte.appendingPathComponent("registro.txt")
    FileManager.default.createFile(atPath: registro.path, contents: nil)
    if let h = try? FileHandle(forWritingTo: registro) { p.standardOutput = h; p.standardError = h }
    p.terminationHandler = { [weak self] _ in DispatchQueue.main.async { self?.servidorTermino() } }
    do { try p.run(); servidor = p } catch {
      pintarAviso("No se pudo arrancar \(nombre):<br>\(error.localizedDescription)")
    }
  }

  // El servidor se cierra solo al instalar una actualización y arranca otra vez: se espera y se recarga.
  func servidorTermino() {
    if saliendo { return }
    esperarServidor()
  }

  func responde(_ listo: @escaping (Bool) -> Void) {
    var r = URLRequest(url: DIRECCION.appendingPathComponent("tema.css"))
    r.timeoutInterval = 2
    r.cachePolicy = .reloadIgnoringLocalCacheData
    URLSession(configuration: .ephemeral).dataTask(with: r) { _, resp, _ in
      DispatchQueue.main.async { listo(resp is HTTPURLResponse) }
    }.resume()
  }

  func esperarServidor(_ intento: Int = 0) {
    if intento == 0 { if esperando { return }; esperando = true }
    responde { ya in
      if self.saliendo { self.esperando = false; return }
      if ya {
        self.esperando = false
        self.reintentos = 0
        self.vista.load(URLRequest(url: DIRECCION))
        return
      }
      // Si en 20 segundos nadie contesta y no hay servidor, se arranca otra vez (una sola vez).
      if intento == 40, self.servidor?.isRunning != true, self.reintentos == 0 {
        self.reintentos += 1
        self.arrancarServidor()
      }
      if intento >= 240 {
        self.esperando = false
        let reg = self.soporte.appendingPathComponent("registro.txt").path
        self.pintarAviso("\(self.nombre) no pudo arrancar.<br><small>Cierra la app y vuelve a abrirla. Si sigue igual, manda el archivo:<br>\(reg)</small>")
        return
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.esperarServidor(intento + 1) }
    }
  }

  // Cierra el servidor con calma (hace su respaldo). Después de una actualización el servidor es otro
  // proceso, así que se busca el que está escuchando en el puerto.
  func detenerServidor() {
    var pids = Set<Int32>()
    if let p = servidor, p.isRunning { pids.insert(p.processIdentifier) }
    let l = Process()
    l.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
    l.arguments = ["-nP", "-ti", "tcp:\(PUERTO)", "-sTCP:LISTEN"]
    let tubo = Pipe()
    l.standardOutput = tubo
    l.standardError = FileHandle.nullDevice
    if (try? l.run()) != nil {
      let datos = tubo.fileHandleForReading.readDataToEndOfFile()
      l.waitUntilExit()
      for s in (String(data: datos, encoding: .utf8) ?? "").split(whereSeparator: \.isNewline) {
        if let pid = Int32(s.trimmingCharacters(in: .whitespaces)) { pids.insert(pid) }
      }
    }
    for pid in pids { kill(pid, SIGTERM) }
    for _ in 0..<100 {
      if pids.allSatisfy({ kill($0, 0) != 0 }) { return }
      usleep(100_000)
    }
  }

  // Al dar clic en la X (o Cmd+Q) no se cierra de golpe: se muestra la pantalla de Salir del programa
  // (cerrar el turno o dejarlo abierto). Si no hay sesión o la página no contesta, se cierra.
  func preguntarAntesDeCerrar() {
    if preguntando { return }
    preguntando = true
    var contesto = false
    vista.evaluateJavaScript("window.omigaventaCerrar ? window.omigaventaCerrar() : false") { r, _ in
      contesto = true
      self.preguntando = false
      if (r as? Bool) != true { self.cerrarYa = true; NSApp.terminate(nil) }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
      if !contesto { self.preguntando = false; self.cerrarYa = true; NSApp.terminate(nil) }
    }
  }

  func windowShouldClose(_ w: NSWindow) -> Bool {
    if w !== ventana || cerrarYa || saliendo { return true }
    preguntarAntesDeCerrar()
    return false
  }

  @objc func seApaga(_ n: Notification) { cerrarYa = true }

  func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
    if saliendo { return .terminateNow }
    if !cerrarYa && vista.url?.host != nil {
      preguntarAntesDeCerrar()
      return .terminateCancel
    }
    saliendo = true
    ventana.orderOut(nil)
    DispatchQueue.global().async {
      self.detenerServidor()
      DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) }
    }
    return .terminateLater
  }

  func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
    ventana.makeKeyAndOrderFront(nil)
    return true
  }

  // ───────────── Ventana y menú ─────────────

  func armarVentana() {
    let c = WKWebViewConfiguration()
    c.preferences.javaScriptCanOpenWindowsAutomatically = true
    // window.print no hace nada en las vistas web de Mac: se avisa a la app y la app imprime.
    let control = WKUserContentController()
    control.addUserScript(WKUserScript(source: """
      window.print = function () {
        try { window.webkit.messageHandlers.imprimir.postMessage({ direccion: location.href, principal: window === window.top }); } catch (e) {}
      };
      """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    control.add(self, name: "imprimir")
    control.add(self, name: "cerrar")
    c.userContentController = control
    vista = WKWebView(frame: .zero, configuration: c)
    vista.navigationDelegate = self
    vista.uiDelegate = self
    let pantalla = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    ventana = NSWindow(contentRect: pantalla.insetBy(dx: 30, dy: 30), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                       backing: .buffered, defer: false)
    ventana.title = nombre
    ventana.minSize = NSSize(width: 800, height: 550)
    ventana.contentView = vista
    ventana.delegate = self
    ventana.isReleasedWhenClosed = false
    ventana.setFrameAutosaveName("Omigaventa")
    titulos.append(vista.observe(\.title) { [weak self] v, _ in
      guard let self = self else { return }
      self.ventana.title = (v.title ?? "").isEmpty ? self.nombre : v.title!
    })
    ventana.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  func armarMenu() {
    let barra = NSMenu()
    func agregar(_ titulo: String, _ m: NSMenu) { let i = NSMenuItem(); i.submenu = m; m.title = titulo; barra.addItem(i) }
    let app = NSMenu()
    app.addItem(withTitle: "Acerca de \(nombre)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: "Ocultar \(nombre)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    app.addItem(.separator())
    app.addItem(withTitle: "Salir de \(nombre)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    agregar(nombre, app)
    let edicion = NSMenu()
    edicion.addItem(withTitle: "Deshacer", action: Selector(("undo:")), keyEquivalent: "z")
    edicion.addItem(withTitle: "Rehacer", action: Selector(("redo:")), keyEquivalent: "Z")
    edicion.addItem(.separator())
    edicion.addItem(withTitle: "Cortar", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edicion.addItem(withTitle: "Copiar", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edicion.addItem(withTitle: "Pegar", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edicion.addItem(withTitle: "Seleccionar todo", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    agregar("Edición", edicion)
    let ver = NSMenu()
    let recargar = ver.addItem(withTitle: "Volver a cargar", action: #selector(volverACargar), keyEquivalent: "r")
    recargar.target = self
    let completa = ver.addItem(withTitle: "Pantalla completa", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
    completa.keyEquivalentModifierMask = [.command, .control]
    agregar("Ver", ver)
    let ventanaMenu = NSMenu()
    ventanaMenu.addItem(withTitle: "Minimizar", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    ventanaMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    agregar("Ventana", ventanaMenu)
    NSApp.mainMenu = barra
    NSApp.windowsMenu = ventanaMenu
  }

  @objc func volverACargar() {
    if esperando { return }
    if vista.url?.host == nil { esperarServidor() } else { vista.reload() }
  }

  func pintarAviso(_ texto: String) {
    vista.loadHTMLString("""
      <!doctype html><meta charset="utf-8"><body style="margin:0;height:100vh;display:flex;align-items:center;justify-content:center;
      font:17px -apple-system,sans-serif;color:#475569;text-align:center;background:#f8fafc"><div>\(texto)</div></body>
      """, baseURL: nil)
  }

  // Al cerrar la ventana principal se cierra el programa; las ventanitas solo se cierran.
  func windowWillClose(_ n: Notification) {
    guard let w = n.object as? NSWindow else { return }
    if w === ventana { NSApp.terminate(nil) } else { ventanitas.removeAll { $0 === w } }
  }

  // ───────────── Navegación ─────────────

  func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    if a.shouldPerformDownload { decisionHandler(.download); return }
    if let u = a.request.url, esFuera(u) {
      NSWorkspace.shared.open(u)
      decisionHandler(.cancel)
      return
    }
    decisionHandler(.allow)
  }

  func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    if let h = r.response as? HTTPURLResponse,
       let d = h.value(forHTTPHeaderField: "Content-Disposition"), d.lowercased().hasPrefix("attachment") {
      decisionHandler(.download)
      return
    }
    decisionHandler(r.canShowMIMEType ? .allow : .download)
  }

  // Si el servidor se está reiniciando (por una actualización), se espera y se vuelve a cargar.
  func fallo(_ w: WKWebView, _ e: Error) {
    guard w === vista, !saliendo else { return }
    let codigo = (e as NSError).code
    if [NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut, NSURLErrorNotConnectedToInternet].contains(codigo) {
      pintarAviso("Abriendo \(nombre)…")
      esperarServidor()
    }
  }
  func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { fallo(w, e) }
  func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { fallo(w, e) }
  func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }

  // ───────────── Descargas (Excel, XML, respaldos): van a la carpeta Descargas ─────────────

  func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { d.delegate = self }
  func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) { d.delegate = self }

  func download(_ d: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
    let fm = FileManager.default
    let carpeta = fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    let limpio = suggestedFilename.replacingOccurrences(of: "/", with: "-")
    var destino = carpeta.appendingPathComponent(limpio.isEmpty ? "descarga" : limpio)
    let base = destino.deletingPathExtension().lastPathComponent, ext = destino.pathExtension
    var n = 2
    while fm.fileExists(atPath: destino.path) {
      destino = carpeta.appendingPathComponent("\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)"))
      n += 1
    }
    descargas[ObjectIdentifier(d)] = destino
    completionHandler(destino)
  }

  func downloadDidFinish(_ d: WKDownload) {
    if let u = descargas.removeValue(forKey: ObjectIdentifier(d)) { NSWorkspace.shared.activateFileViewerSelecting([u]) }
  }

  func download(_ d: WKDownload, didFailWithError e: Error, resumeData: Data?) {
    descargas.removeValue(forKey: ObjectIdentifier(d))
    aviso("No se pudo descargar el archivo.\n\n\(e.localizedDescription)")
  }

  // ───────────── Mensajes, archivos y ventanitas ─────────────

  func aviso(_ texto: String) {
    let a = NSAlert()
    a.messageText = nombre
    a.informativeText = texto
    a.addButton(withTitle: "Aceptar")
    a.runModal()
  }

  func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo,
               completionHandler: @escaping () -> Void) {
    aviso(m)
    completionHandler()
  }

  func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo,
               completionHandler: @escaping (Bool) -> Void) {
    let a = NSAlert()
    a.messageText = nombre
    a.informativeText = m
    a.addButton(withTitle: "Aceptar")
    a.addButton(withTitle: "Cancelar")
    completionHandler(a.runModal() == .alertFirstButtonReturn)
  }

  func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt p: String, defaultText: String?, initiatedByFrame f: WKFrameInfo,
               completionHandler: @escaping (String?) -> Void) {
    let a = NSAlert()
    a.messageText = nombre
    a.informativeText = p
    let campo = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
    campo.stringValue = defaultText ?? ""
    a.accessoryView = campo
    a.addButton(withTitle: "Aceptar")
    a.addButton(withTitle: "Cancelar")
    a.window.initialFirstResponder = campo
    completionHandler(a.runModal() == .alertFirstButtonReturn ? campo.stringValue : nil)
  }

  // Elegir archivos (logotipo, Excel de productos, certificados del SAT…).
  func webView(_ w: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame f: WKFrameInfo,
               completionHandler: @escaping ([URL]?) -> Void) {
    let o = NSOpenPanel()
    o.allowsMultipleSelection = p.allowsMultipleSelection
    o.canChooseDirectories = p.allowsDirectories
    o.canChooseFiles = true
    o.beginSheetModal(for: w.window ?? ventana) { r in completionHandler(r == .OK ? o.urls : nil) }
  }

  // window.open y target=_blank: WhatsApp al navegador; lo demás (Mercado Pago, PDF) en una ventanita.
  func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction,
               windowFeatures f: WKWindowFeatures) -> WKWebView? {
    if let u = a.request.url, esFuera(u) { NSWorkspace.shared.open(u); return nil }
    let v = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 720), configuration: c)
    v.navigationDelegate = self
    v.uiDelegate = self
    let win = NSWindow(contentRect: v.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    win.contentView = v
    win.isReleasedWhenClosed = false
    win.delegate = self
    win.title = nombre
    titulos.append(v.observe(\.title) { [weak win] v, _ in if let t = v.title, !t.isEmpty { win?.title = t } })
    win.center()
    win.makeKeyAndOrderFront(nil)
    ventanitas.append(win)
    return v
  }

  func webViewDidClose(_ w: WKWebView) {
    if w !== vista { w.window?.close() }
  }

  // ───────────── Imprimir ─────────────

  func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
    if m.name == "cerrar" { cerrarYa = true; NSApp.terminate(nil); return }
    guard m.name == "imprimir", let d = m.body as? [String: Any] else { return }
    let origen = m.webView ?? vista!
    if (d["principal"] as? Bool) == true { imprimir(origen); return }
    // Lo pidió un marco escondido (el ticket): se abre esa misma página aparte y, cuando está lista
    // (la página vuelve a llamar a window.print), se imprime.
    guard let texto = d["direccion"] as? String, let u = URL(string: texto), u.host == DIRECCION.host else { return }
    impresion?.0.close()
    let c = WKWebViewConfiguration()
    c.websiteDataStore = vista.configuration.websiteDataStore
    c.userContentController = vista.configuration.userContentController
    let v = WKWebView(frame: NSRect(x: 0, y: 0, width: 420, height: 900), configuration: c)
    v.navigationDelegate = self
    v.uiDelegate = self
    let w = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 420, height: 900), styleMask: .borderless, backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.contentView = v
    w.orderBack(nil)
    impresion = (w, v)
    v.load(URLRequest(url: u))
    // Si en 30 segundos no estuvo listo, se descarta.
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak v] in
      if let v = v, self.impresion?.1 === v, self.imprimiendo == nil { self.impresion?.0.close(); self.impresion = nil }
    }
  }

  var imprimiendo: NSPrintOperation?

  func imprimir(_ v: WKWebView) {
    if imprimiendo != nil { return }
    let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
    info.horizontalPagination = .fit
    info.verticalPagination = .automatic
    info.isHorizontallyCentered = false
    info.isVerticallyCentered = false
    info.leftMargin = 8; info.rightMargin = 8; info.topMargin = 8; info.bottomMargin = 8
    let op = v.printOperation(with: info)
    op.showsPrintPanel = true
    op.showsProgressPanel = true
    op.view?.frame = v.bounds
    imprimiendo = op
    op.runModal(for: ventana, delegate: self, didRun: #selector(impresionTermino(_:exito:contexto:)), contextInfo: nil)
  }

  @objc func impresionTermino(_ op: NSPrintOperation, exito: Bool, contexto: UnsafeMutableRawPointer?) {
    imprimiendo = nil
    impresion?.0.close()
    impresion = nil
  }
}

let app = NSApplication.shared
let delegado = App()
app.delegate = delegado
app.setActivationPolicy(.regular)
app.run()
