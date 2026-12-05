import { webview } from '@kit.ArkWeb'
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit'
import { filePreview } from '@kit.PreviewKit'
import { systemShare } from '@kit.ShareKit'
import { uniformTypeDescriptor as utd } from '@kit.ArkData'
import { util } from '@kit.ArkTS'
import { common } from '@kit.AbilityKit'
import { rcp } from '@kit.RemoteCommunicationKit'
import { BusinessError } from '@kit.BasicServicesKit'

const HOME = 'https://mooc2-ans.chaoxing.com/mooc2-ans/visit/interaction'
const LOGIN = 'https://passport2.chaoxing.com/login?refer=' + encodeURIComponent(HOME)
const OFFICIAL = /^https:\/\/(?:[a-z0-9-]+\.)*(?:chaoxing|xueyinonline)\.com(?:\/|$)/i
const AUTH = /^https:\/\/passport2[^.]*\.chaoxing\.com\//i
const COURSE_HOME = /^https:\/\/mooc2-ans\.chaoxing\.com\/mooc2-ans\/visit\/interaction\/?(?:[?#]|$)/i
const COVER_HOST = /^https:\/\/(?:[a-z0-9-]+\.)*(?:chaoxing|xueyinonline|cldisk)\.com\//i
const MAX_COVER_BYTES = 2 * 1024 * 1024
const SHARE_CACHE_RETENTION_MS = 24 * 60 * 60 * 1000
const PREVIEW_TYPES = new Map<string, string>([
  ['ppt', 'application/vnd.ms-powerpoint'],
  ['pptx', 'application/vnd.openxmlformats-officedocument.presentationml.presentation'],
  ['doc', 'application/msword'],
  ['docx', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'],
  ['xls', 'application/vnd.ms-excel'],
  ['xlsx', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'],
  ['csv', 'text/csv'],
  ['ofd', 'general.ofd'],
  ['txt', 'text/plain'],
  ['cpp', 'text/x-c++src'],
  ['c', 'text/x-csrc'],
  ['h', 'text/x-chdr'],
  ['java', 'text/x-java'],
  ['xhtml', 'application/xhtml+xml'],
  ['xml', 'text/xml'],
  ['html', 'text/html'],
  ['htm', 'text/html'],
  ['jpg', 'image/jpeg'],
  ['jpeg', 'image/jpeg'],
  ['png', 'image/png'],
  ['gif', 'image/gif'],
  ['webp', 'image/webp'],
  ['bmp', 'image/bmp'],
  ['svg', 'image/svg+xml'],
  ['m4a', 'audio/mp4a-latm'],
  ['aac', 'audio/aac'],
  ['mp3', 'audio/mpeg'],
  ['ogg', 'audio/ogg'],
  ['wav', 'audio/x-wav'],
  ['mp4', 'video/mp4'],
  ['mkv', 'video/x-matroska'],
  ['ts', 'video/mp2ts']
])

interface CourseRow {
  key: string
  name: string
  url: string
  heading: boolean
  locked: boolean
  alternatives?: string[]
  originalName?: string
  pdfOption?: string
  cover?: string
  description?: string
  teacher?: string
  dates?: string
  progressDone?: number
  progressTotal?: number
  groupKey?: string
  taskDone?: boolean
  taskCount?: number
}
interface ReaderResult {
  items: CourseRow[]
  frames: string[]
  failed: number
  auth: boolean
}

enum AttachmentAction {
  Download,
  Preview,
  Batch,
  Dismissed
}

interface BatchChapterRead {
  files: CourseRow[]
  failed: boolean
}

interface BatchAttachment {
  row: CourseRow
  path: string
  name: string
  saved: boolean
}

interface BatchTransfer {
  path: string
  name: string
}

@Component
struct CourseCover {
  @Prop sourceUrl: string = ''
  @State private coverImage: string = ''
  private requestedUrl: string = ''

  private async loadCover(): Promise<void> {
    const url = this.sourceUrl
    if (url === this.requestedUrl || !COVER_HOST.test(url)) return
    this.requestedUrl = url
    let session: rcp.Session | undefined
    try {
      session = rcp.createSession()
      const request = new rcp.Request(url)
      request.headers = { Referer: HOME }
      request.configuration = {
        transfer: { autoRedirect: false, timeout: { connectMs: 4000, transferMs: 6000 } },
        tracing: { httpEventsHandler: { onDownloadProgress: (total: number, received: number): void => {
          if (Math.max(total, received) > MAX_COVER_BYTES) session?.cancel(request)
        } } }
      }
      const response = await session.fetch(request)
      const body = response.body
      const mime = String(response.headers['content-type'] ?? '').split(';')[0].trim().toLowerCase()
        .replace(/^image\/jpg$/, 'image/jpeg')
      if (response.statusCode === 200 && body && body.byteLength > 0 &&
        body.byteLength <= MAX_COVER_BYTES && /^image\/(jpeg|png|webp|gif|bmp)$/.test(mime)) {
        const encoded = await new util.Base64Helper().encodeToString(new Uint8Array(body))
        if (url === this.sourceUrl) this.coverImage = 'data:' + mime + ';base64,' + encoded
      }
    } catch {
      // Leave the placeholder visible if the cover cannot be loaded.
    } finally {
      session?.close()
    }
  }

  build() {
    Stack() {
      SymbolGlyph($r('sys.symbol.book')).fontSize(30).fontColor([$r('app.color.catalog_accent')])
      if (this.coverImage) {
        Image(this.coverImage).width('100%').height('100%').objectFit(ImageFit.Cover)
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.catalog_tint'))
      .accessibilityLevel('no-hide-descendants')
      .onVisibleAreaChange([0.01], (visible: boolean, _ratio: number) => {
        if (visible) void this.loadCover()
      })
  }
}

@Entry
@Component
struct Index {
  private browser: webview.WebviewController = new webview.WebviewController()
  private downloads: webview.WebDownloadDelegate = new webview.WebDownloadDelegate()
  private generation: number = 0
  private loadTimer: number = -1
  private target: string = HOME
  private currentCourse: string = ''
  private currentChapter: string = ''
  private queue: string[] = []
  private visited: Set<string> = new Set<string>()
  private failures: number = 0
  private activeId: string = ''
  private requestedName: string = ''
  private requestedUrl: string = ''
  private alternatives: string[] = []
  private originalName: string = ''
  private nativeTransfer: boolean = false
  private connectTimer: number = -1
  private tempFile: string = ''
  private shareFolder: string = ''
  private attachmentAction: AttachmentAction = AttachmentAction.Download
  private pdfBrowser: webview.WebviewController = new webview.WebviewController()
  private pdfCachePath: string = ''
  private batchReadDone?: (result: BatchChapterRead) => void
  private batchReadFiles: CourseRow[] = []
  private batchChapterUrl: string = ''
  private batchDownloadDone?: (result: BatchTransfer) => void
  private batchWebItem?: webview.WebDownloadItem
  private batchSession?: rcp.Session
  private batchRequest?: rcp.Request
  private batchChapters: CourseRow[] = []
  private batchFiles: BatchAttachment[] = []
  private batchUsedNames: Set<string> = new Set<string>()
  private batchFormat?: boolean
  private batchStopped: boolean = false
  private batchFolder: string = ''
  private batchSequence: number = 0
  @State private selecting: boolean = false
  @State private selectedKeys: string[] = []
  @State private batchActive: boolean = false
  @State private batchWorking: boolean = false
  @State private batchCanStop: boolean = false
  @State private batchReady: number = 0
  @State private batchPending: number = 0
  @State private batchMessage: string = ''
  @State level: number = 0
  @State login: boolean = false
  @State busy: boolean = false
  @State loading: boolean = true
  @State courses: CourseRow[] = []
  @State chapters: CourseRow[] = []
  @State collapsedGroups: string[] = []
  @State catalogWidth: number = 0
  @State files: CourseRow[] = []
  @State courseName: string = ''
  @State chapterName: string = ''
  @State notice: string = ''
  @State transfer: string = ''
  @State pdfTitle: string = ''

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext
  }

  private stopRead(): void {
    this.generation++
    clearTimeout(this.loadTimer)
    this.loading = false
  }

  private armTimeout(): void {
    clearTimeout(this.loadTimer)
    this.loadTimer = setTimeout(() => {
      if (this.batchReadDone) {
        this.finishBatchRead(true)
        return
      }
      this.stopRead()
      this.notice = '读取超时，请重试'
    }, 60000)
  }

  private navigate(url: string): void {
    this.stopRead()
    this.target = url
    this.notice = ''
    this.loading = true
    this.armTimeout()
    try { this.browser.loadUrl(url) } catch {
      if (this.batchReadDone) this.finishBatchRead(true)
      else { this.stopRead(); this.notice = '无法打开，请重试' }
    }
  }

  private reload(): void {
    this.exitSelection()
    this.queue = []
    this.visited.clear()
    this.failures = 0
    if (this.level === 2) this.files = []
    this.navigate(this.level === 0 ? HOME : this.level === 1 ? this.currentCourse : this.currentChapter)
  }

  private resumeCourses(): void {
    this.login = false
    if (this.batchReadDone) {
      this.beginBatchRead()
    } else {
      this.reload()
    }
  }

  private async loaded(url: string): Promise<void> {
    if (this.batchActive && !this.batchReadDone) return
    if (AUTH.test(url) || (this.login && !OFFICIAL.test(url))) {
      this.stopRead()
      this.login = true
      return
    }
    if (!OFFICIAL.test(url)) return
    if (this.login) {
      if (!COURSE_HOME.test(url)) return
      if (this.batchReadDone || this.level !== 0) { this.resumeCourses(); return }
      this.login = false
      this.target = HOME
      this.loading = true
      this.armTimeout()
    }
    if (!this.loading || (url.split('#')[0] !== this.target.split('#')[0] &&
      !(this.target === HOME && COURSE_HOME.test(url)))) return
    const round = ++this.generation
    try {
      const script = this.context().resourceManager.getRawFileContentSync(
        this.batchReadDone || this.level === 2 ? 'scan.js' : 'catalog.js')
      await this.browser.runJavaScript(util.TextDecoder.create('utf-8').decodeToString(script) + '\n;void 0')
      while (round === this.generation) {
        const raw = await this.browser.runJavaScript(
          'window.__courseReader?.ready ? JSON.stringify(window.__courseReader) : ""')
        if (round !== this.generation) return
        if (raw && raw !== '""' && raw !== 'null') {
          const data = JSON.parse(raw.startsWith('"') ? JSON.parse(raw) as string : raw) as ReaderResult
          if (data.auth) {
            this.stopRead()
            this.login = true
            try { this.browser.loadUrl(LOGIN) } catch {
              if (this.batchReadDone) this.finishBatchRead(true)
            }
            return
          }
          this.failures += data.failed
          if (!this.batchReadDone && this.level === 0) this.courses = data.items
          else if (!this.batchReadDone && this.level === 1) this.chapters = data.items
          else {
            const files = this.batchReadDone ? this.batchReadFiles : this.files
            const keys = new Set<string>(files.map((item: CourseRow): string => item.key))
            const merged = files.concat(data.items.filter((item: CourseRow): boolean => !keys.has(item.key)))
            if (this.batchReadDone) this.batchReadFiles = merged
            else this.files = merged
            this.visited.add(url)
            for (const frame of data.frames) {
              if (OFFICIAL.test(frame) && !this.visited.has(frame) && !this.queue.includes(frame)) this.queue.push(frame)
            }
            const next = this.queue.shift()
            if (next) { this.navigate(next); return }
          }
          if (this.batchReadDone) {
            this.finishBatchRead(this.failures > 0)
            return
          }
          this.stopRead()
          this.notice = this.failures ? '部分内容读取失败' : ''
          return
        }
        await new Promise<void>((done: () => void) => { setTimeout(done, 200) })
      }
    } catch {
      if (round === this.generation) {
        if (this.batchReadDone) this.finishBatchRead(true)
        else { this.stopRead(); this.notice = '读取失败，请重试' }
      }
    }
  }

  private clearTransfer(message: string): void {
    clearTimeout(this.connectTimer)
    if (this.tempFile) {
      try { fs.unlinkSync(this.tempFile) } catch {}
    }
    if (this.shareFolder) {
      try { fs.rmdirSync(this.shareFolder) } catch {}
    }
    this.tempFile = ''
    this.shareFolder = ''
    this.activeId = ''
    this.requestedName = ''
    this.requestedUrl = ''
    this.alternatives = []
    this.nativeTransfer = false
    this.busy = false
    this.transfer = message
  }

  private async writeSavedFile(path: string, target: string): Promise<void> {
    const output = await fs.open(target, fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
    try { await fs.copyFile(path, output.fd) } finally { await fs.close(output) }
  }

  private safeAttachmentName(name: string): string {
    const filename = name.replace(/[\\/:*?"<>|\u0000-\u001f]/g, '_')
    return !filename.trim() || filename === '.' || filename === '..' ? '章节附件' : filename
  }

  private async exportFile(name: string): Promise<void> {
    let message = '未保存文件'
    try {
      const dialog = new picker.DocumentViewPicker(this.context())
      this.transfer = '请选择保存位置'
      const targets = await dialog.save({ newFileNames: [name] })
      if (targets.length) {
        await this.writeSavedFile(this.tempFile, targets[0])
        message = '已保存 ' + name
      }
    } catch (error) { message = '保存失败，请重新选择位置（' + (error as BusinessError).code + '）' }
    finally { this.clearTransfer(message) }
  }

  private async chooseDownloadAction(): Promise<void> {
    const name = this.safeAttachmentName(this.requestedName)
    this.transfer = ''
    while (true) {
      let choice: number
      try {
        const result = await this.getUIContext().getPromptAction().showActionMenu({
          title: name,
          buttons: [
            { text: '系统分享', color: $r('app.color.course_back_text') },
            { text: '保存到文件', color: $r('app.color.course_back_text') }
          ]
        })
        choice = result.index
      } catch {
        this.clearTransfer('')
        return
      }
      if (choice === 1) {
        await this.exportFile(name)
        return
      }
      if (choice !== 0 || await this.shareFile(name)) {
        this.clearTransfer('')
        return
      }
      this.transfer = '无法打开系统分享'
    }
  }

  private async shareFile(name: string): Promise<boolean> {
    try {
      const context = this.context()
      if (!this.shareFolder) {
        const root = context.cacheDir + '/course-share'
        if (!fs.accessSync(root)) fs.mkdirSync(root)
        this.pruneShareCache(root)
        this.shareFolder = fs.mkdtempSync(root + '/' + Date.now() + '-XXXXXX')
      }
      const path = this.shareFolder + '/' + name
      if (this.tempFile !== path) {
        fs.renameSync(this.tempFile, path)
        this.tempFile = path
      }
      const extension = name.match(/\.[a-z0-9]+$/i)?.[0]?.toLowerCase() || ''
      const type = extension ? utd.getUniformDataTypeByFilenameExtension(extension) : ''
      const controller = new systemShare.ShareController(new systemShare.SharedData({
        utd: !type || type.startsWith('flex.') ? utd.UniformDataType.FILE : type,
        uri: fileUri.getUriFromPath(path),
        title: name
      }))
      let onDismiss: () => void = () => {}
      const dismissed = new Promise<void>((resolve: () => void) => { onDismiss = resolve })
      controller.on('dismiss', onDismiss)
      try {
        await controller.show(context, {
          previewMode: systemShare.SharePreviewMode.DEFAULT,
          selectionMode: systemShare.SelectionMode.SINGLE
        })
        // 分享面板关闭后，接收应用仍可能读取这个文件。
        this.tempFile = ''
        this.shareFolder = ''
        await dismissed
        return true
      } finally {
        try { controller.off('dismiss', onDismiss) } catch {}
      }
    } catch {
      return false
    }
  }

  private pruneShareCache(root: string): void {
    const cutoff = Date.now() - SHARE_CACHE_RETENTION_MS
    try {
      for (const entry of fs.listFileSync(root)) {
        const timestamp = Number(entry.match(/^(\d+)-[a-z0-9]{6}$/i)?.[1])
        if (timestamp < cutoff) {
          try { fs.rmdirSync(root + '/' + entry) } catch {}
        }
      }
    } catch {}
  }

  private async finishAttachment(): Promise<void> {
    this.activeId = ''
    this.nativeTransfer = true
    if (this.attachmentAction === AttachmentAction.Batch) {
      this.finishBatchDownload(true)
      return
    }
    if (this.attachmentAction === AttachmentAction.Download) {
      await this.chooseDownloadAction()
      return
    }
    let message = ''
    try {
      if (this.attachmentAction === AttachmentAction.Dismissed) return
      const extension = this.requestedName.match(/\.([a-z0-9]+)$/i)?.[1]?.toLowerCase() || ''
      this.transfer = '正在打开预览…'
      const mimeType = PREVIEW_TYPES.get(extension)
      if (!mimeType && extension !== 'pdf') {
        message = '此文件暂时无法预览，可下载后打开'
        return
      }
      const context = this.context()
      const folder = context.cacheDir + '/course-preview'
      if (!fs.accessSync(folder)) fs.mkdirSync(folder)
      const filename = 'preview-' + Date.now() + '.' + extension
      const path = folder + '/' + filename
      fs.renameSync(this.tempFile, path)
      this.tempFile = path
      if (extension === 'pdf') {
        this.pdfCachePath = path
        this.tempFile = ''
        this.pdfTitle = this.requestedName
        return
      }
      const uri = fileUri.getUriFromPath(path)
      if (!await filePreview.canPreview(context, uri)) {
        message = '此文件暂时无法预览，可下载后打开'
        return
      }
      if (!this.previewRequested()) return
      const info: filePreview.PreviewInfo = { uri: uri, title: this.requestedName, mimeType: mimeType || '' }
      await filePreview.openPreview(context, info)
      if (!this.previewRequested()) {
        await filePreview.closePreview(context)
        return
      }
      // 预览窗口在打开后仍需读取文件。下次成功打开附件时清理上一份。
      this.tempFile = ''
      try {
        for (const prior of fs.listFileSync(folder)) {
          if (prior !== filename) {
            try { fs.unlinkSync(folder + '/' + prior) } catch {}
          }
        }
      } catch {}
    } catch {
      message = '预览失败，可重试或下载后打开'
    } finally {
      this.clearTransfer(this.previewRequested() ? message : '')
    }
  }

  private previewRequested(): boolean {
    return this.attachmentAction === AttachmentAction.Preview
  }

  private closePdf(): void {
    this.pdfTitle = ''
    try { fs.unlinkSync(this.pdfCachePath) } catch {}
    this.pdfCachePath = ''
  }

  private pdfPreviewFailed(): void {
    if (!this.pdfTitle) return
    this.closePdf()
    this.transfer = '无法预览此 PDF，可下载后打开'
  }

  private async retryDownload(): Promise<void> {
    if (this.nativeTransfer || !this.busy) return
    this.nativeTransfer = true
    clearTimeout(this.connectTimer)
    this.activeId = ''
    this.cancelBatchWebItem()
    let failure = '未能取得附件'
    while (this.requestedUrl && this.attachmentAction !== AttachmentAction.Dismissed &&
      (!this.batchDownloadDone || !this.batchStopped)) {
      if (this.tempFile) {
        try { fs.unlinkSync(this.tempFile) } catch {}
      }
      this.tempFile = this.batchDownloadDone ? this.nextBatchPath() : this.context().cacheDir + '/attachment-' + Date.now()
      this.transfer = '正在重新连接…'
      try {
        failure = await this.fetchFile()
      } catch (error) {
        failure = '网络请求失败（' + (error as BusinessError).code + '）'
      }
      if (!failure && (!this.batchDownloadDone || !this.batchStopped)) {
        await this.finishAttachment()
        return
      }
      const next = this.alternatives.shift()
      if (!next) break
      this.requestedUrl = next
      this.requestedName = this.originalName
    }
    if (this.batchDownloadDone) {
      this.finishBatchDownload(false)
      return
    }
    this.clearTransfer(this.attachmentAction === AttachmentAction.Dismissed ? '' :
      failure + '，请重新进入章节后重试')
  }

  private async fetchFile(): Promise<string> {
    const session = rcp.createSession()
    try {
      const request = new rcp.Request(this.requestedUrl)
      const origin = this.browser.getUrl().match(/^https:\/\/[^/]+/)
      if (origin && OFFICIAL.test(origin[0])) request.headers = { 'Referer': origin[0] + '/' }
      request.configuration = {
        transfer: { autoRedirect: true, timeout: this.batchDownloadDone ? { connectMs: 12000 } : undefined },
        tracing: { httpEventsHandler: { onDownloadProgress: (total: number, received: number): void => {
          if (total > 0 && this.attachmentAction !== AttachmentAction.Dismissed)
            this.transfer = '正在下载 ' + Math.floor(received * 100 / total) + '%'
        } } }
      }
      if (this.batchDownloadDone) {
        this.batchSession = session
        this.batchRequest = request
      }
      request.destination = { kind: 'file', file: this.tempFile }
      const response = await session.fetch(request)
      if (response.statusCode !== 200) {
        return '文件服务器返回 ' + response.statusCode
      }
      return this.checkFile()
    } finally {
      this.batchSession = undefined
      this.batchRequest = undefined
      session.close()
    }
  }

  private checkFile(): string {
    try {
      if (fs.statSync(this.tempFile).size === 0) return '服务器返回了空文件'
      if (/\.(pdf|pptx?)$/i.test(this.requestedName)) {
        const header = new ArrayBuffer(1024)
        const file = fs.openSync(this.tempFile, fs.OpenMode.READ_ONLY)
        let length = 0
        try { length = fs.readSync(file.fd, header) } finally { fs.closeSync(file) }
        const bytes = new Uint8Array(header, 0, length)
        if (/\.pptx?$/i.test(this.requestedName)) {
          const magic: number[] = /\.pptx$/i.test(this.requestedName) ? [80, 75, 3, 4] :
            [208, 207, 17, 224, 161, 177, 26, 225]
          return magic.every((byte: number, index: number): boolean => bytes[index] === byte) ?
            '' : '服务器未返回对应格式的演示文稿'
        }
        if (!util.TextDecoder.create('utf-8').decodeToString(bytes).includes('%PDF-')) {
          return '服务器未返回 PDF'
        }
      }
      return ''
    } catch { return '无法读取下载的文件' }
  }

  private setupDownloads(): void {
    this.downloads.onBeforeDownload((item: webview.WebDownloadItem) => {
      if (this.nativeTransfer || this.activeId || !this.busy || !this.requestedName) { item.cancel(); return }
      if (this.batchDownloadDone) {
        try {
          const original = item.getOriginalUrl()
          if (original && original !== this.requestedUrl && item.getUrl() !== this.requestedUrl) {
            item.cancel()
            return
          }
        } catch {
          // API 17 的下载回调只提供跳转后的地址。
        }
      }
      if (/text\/html/i.test(item.getMimeType())) {
        item.cancel()
        this.retryDownload()
        return
      }
      clearTimeout(this.connectTimer)
      this.activeId = item.getGuid()
      if (this.batchDownloadDone) this.batchWebItem = item
      this.tempFile = this.batchDownloadDone ? this.nextBatchPath() : this.context().cacheDir + '/course-' + this.activeId
      try { item.start(this.tempFile) } catch { this.retryDownload() }
    })
    this.downloads.onDownloadUpdated((item: webview.WebDownloadItem) => {
      if (item.getGuid() === this.activeId && this.attachmentAction !== AttachmentAction.Dismissed &&
        item.getPercentComplete() >= 0)
        this.transfer = '正在下载 ' + item.getPercentComplete() + '%'
    })
    this.downloads.onDownloadFailed((item: webview.WebDownloadItem) => {
      if (item.getGuid() === this.activeId) this.retryDownload()
    })
    this.downloads.onDownloadFinish((item: webview.WebDownloadItem) => {
      if (item.getGuid() !== this.activeId) return
      this.batchWebItem = undefined
      if (this.checkFile()) this.retryDownload()
      else this.finishAttachment()
    })
    try { this.browser.setDownloadDelegate(this.downloads) } catch { this.transfer = '下载组件初始化失败，请重新打开应用' }
  }

  private startAttachment(row: CourseRow, asPdf: boolean, action: AttachmentAction): boolean {
    const url = asPdf ? row.pdfOption || '' : row.url
    if (this.busy || !/^https:\/\//i.test(url)) return false
    this.attachmentAction = action
    this.requestedName = asPdf ? row.name.replace(/\.pptx?$/i, '.pdf') : row.name
    this.requestedUrl = url
    this.alternatives = asPdf ? [] : (row.alternatives || []).slice()
    this.originalName = asPdf ? this.requestedName : row.originalName || row.name
    if (asPdf && action === AttachmentAction.Preview) {
      this.alternatives = [row.url].concat(row.alternatives || [])
      this.originalName = row.originalName || row.name
    }
    this.transfer = '正在连接…'
    this.busy = true
    this.connectTimer = setTimeout(() => { this.retryDownload() }, 12000)
    try { this.browser.startDownload(url) } catch { this.retryDownload() }
    return true
  }

  private select(row: CourseRow, asPdf: boolean = false, action: AttachmentAction = AttachmentAction.Download): void {
    if (this.batchActive || row.locked || row.heading) return
    if (this.selecting) {
      this.toggleSelection(row)
      return
    }
    if (this.level === 2) {
      this.startAttachment(row, asPdf, action)
      return
    }
    if (!OFFICIAL.test(row.url)) return
    if (this.level === 0) {
      this.courseName = row.name
      this.currentCourse = row.url
      this.chapters = []
      this.collapsedGroups = []
    } else {
      this.chapterName = row.name
      this.currentChapter = row.url
    }
    this.level++
    this.reload()
  }

  private selectableRows(): CourseRow[] {
    const rows = this.level === 1 ? this.chapters : this.files
    return rows.filter((row: CourseRow): boolean => this.canSelect(row))
  }

  private canSelect(row: CourseRow): boolean {
    return !row.locked && !row.heading && (this.level === 1 ? OFFICIAL.test(row.url) : /^https:\/\//i.test(row.url))
  }

  private toggleSelection(row: CourseRow): void {
    if (!this.canSelect(row)) return
    this.selectedKeys = this.selectedKeys.includes(row.key) ?
      this.selectedKeys.filter((key: string): boolean => key !== row.key) : this.selectedKeys.concat(row.key)
  }

  private exitSelection(): void {
    this.selecting = false
    this.selectedKeys = []
  }

  private toggleAll(): void {
    const keys = this.selectableRows().map((row: CourseRow): string => row.key)
    this.selectedKeys = this.selectedKeys.length === keys.length ? [] : keys
  }

  private beginBatchRead(): void {
    this.queue = []
    this.visited.clear()
    this.failures = 0
    this.batchReadFiles = []
    this.navigate(this.batchChapterUrl)
  }

  private readBatchChapter(url: string): Promise<BatchChapterRead> {
    return new Promise<BatchChapterRead>((resolve: (result: BatchChapterRead) => void) => {
      this.batchReadDone = resolve
      this.batchChapterUrl = url
      this.beginBatchRead()
    })
  }

  private finishBatchRead(failed: boolean): void {
    this.stopRead()
    const done = this.batchReadDone
    this.batchReadDone = undefined
    this.batchChapterUrl = ''
    const files = this.batchReadFiles
    this.batchReadFiles = []
    done?.({ files: files, failed: failed })
  }

  private nextBatchPath(): string {
    return this.batchFolder + '/' + ++this.batchSequence
  }

  private cancelBatchWebItem(): void {
    const item = this.batchWebItem
    this.batchWebItem = undefined
    try { item?.cancel() } catch {}
  }

  private finishBatchDownload(success: boolean): void {
    const done = this.batchDownloadDone
    this.batchDownloadDone = undefined
    const result: BatchTransfer = { path: success ? this.tempFile : '', name: this.requestedName }
    if (success) this.tempFile = ''
    this.clearTransfer('')
    done?.(result)
  }

  private downloadBatchFile(row: CourseRow): Promise<BatchTransfer> {
    return new Promise<BatchTransfer>((resolve: (result: BatchTransfer) => void) => {
      this.batchDownloadDone = resolve
      if (!this.startAttachment(row, this.batchFormat === true && !!row.pdfOption, AttachmentAction.Batch)) {
        this.finishBatchDownload(false)
      }
    })
  }

  private stopBatch(): void {
    this.batchStopped = true
    this.batchCanStop = false
    if (this.batchReadDone) {
      this.login = false
      this.finishBatchRead(true)
    }
    if (!this.batchDownloadDone) return
    if (this.nativeTransfer) {
      if (this.batchRequest) {
        try { this.batchSession?.cancel(this.batchRequest) } catch {}
      }
    } else {
      this.activeId = ''
      this.cancelBatchWebItem()
      this.finishBatchDownload(false)
    }
  }

  private startBatch(): void {
    const selected = new Set<string>(this.selectedKeys)
    const rows = this.selectableRows().filter((row: CourseRow): boolean => selected.has(row.key))
    if (this.busy || this.loading || this.batchActive || !rows.length) return
    try {
      this.batchFolder = fs.mkdtempSync(this.context().cacheDir + '/batch-XXXXXX')
    } catch {
      this.transfer = '无法创建下载缓存，请检查存储空间'
      return
    }
    this.batchSequence = 0
    this.batchActive = true
    this.transfer = ''
    this.exitSelection()
    if (this.level === 1) {
      this.batchChapters = rows
    } else {
      this.addBatchFiles(rows)
    }
    void this.runBatch()
  }

  private addBatchFiles(rows: CourseRow[]): void {
    const seen = new Set<string>(this.batchFiles.map((file: BatchAttachment): string => file.row.key))
    for (const row of rows) {
      if (row.heading || row.locked || !/^https:\/\//i.test(row.url) || seen.has(row.key)) continue
      seen.add(row.key)
      this.batchFiles.push({ row: row, name: '', path: '', saved: false })
    }
  }

  private async chooseBatchFormat(): Promise<boolean> {
    if (this.batchFormat !== undefined || !this.batchFiles.some((file: BatchAttachment): boolean => !!file.row.pdfOption)) {
      return true
    }
    this.batchCanStop = false
    try {
      const result = await this.getUIContext().getPromptAction().showActionMenu({
        title: `已找到 ${this.batchFiles.length} 份附件，选择课件格式`,
        buttons: [
          { text: '优先 PPT 原稿', color: $r('app.color.course_back_text') },
          { text: '优先 PDF', color: $r('app.color.course_back_text') }
        ]
      })
      this.batchFormat = result.index === 1
      return true
    } catch {
      this.batchStopped = true
      return false
    }
  }

  private uniqueBatchName(name: string): string {
    const safeName = this.safeAttachmentName(name)
    const dot = safeName.lastIndexOf('.')
    const stem = dot > 0 ? safeName.slice(0, dot) : safeName
    const suffix = dot > 0 ? safeName.slice(dot) : ''
    let candidate = safeName
    let serial = 2
    while (this.batchUsedNames.has(candidate.toLowerCase())) {
      candidate = `${stem} (${serial++})${suffix}`
    }
    this.batchUsedNames.add(candidate.toLowerCase())
    return candidate
  }

  private async runBatch(): Promise<void> {
    if (this.batchWorking) return
    this.batchWorking = true
    this.batchCanStop = true
    this.batchStopped = false
    try {
      const remaining: CourseRow[] = []
      for (let i = 0; i < this.batchChapters.length; i++) {
        const chapter = this.batchChapters[i]
        if (!this.batchStopped) {
          this.batchMessage = `正在读取小节 ${i + 1} / ${this.batchChapters.length}　${chapter.name}，已找到 ${this.batchFiles.length} 份附件`
          const result = await this.readBatchChapter(chapter.url)
          this.addBatchFiles(result.files)
          if (!result.failed) continue
        }
        remaining.push(chapter)
      }
      this.batchChapters = remaining
      if (this.batchStopped || !await this.chooseBatchFormat()) return
      this.batchCanStop = true
      for (let i = 0; i < this.batchFiles.length && !this.batchStopped; i++) {
        const file = this.batchFiles[i]
        if (file.saved || file.path) continue
        this.batchMessage = `正在下载 ${i + 1} / ${this.batchFiles.length}　${file.row.name}`
        const result = await this.downloadBatchFile(file.row)
        if (!result.path) continue
        file.name = this.uniqueBatchName(result.name)
        file.path = result.path
      }
    } finally {
      this.batchWorking = false
      this.batchCanStop = false
      this.updateBatchSummary()
    }
    if (this.batchReady && !this.batchStopped) await this.saveBatch()
  }

  private updateBatchSummary(): void {
    this.batchReady = this.batchFiles.filter((file: BatchAttachment): boolean => !!file.path).length
    const saved = this.batchFiles.filter((file: BatchAttachment): boolean => file.saved).length
    const waiting = this.batchFiles.length - saved - this.batchReady
    this.batchPending = waiting + this.batchChapters.length
    const parts: string[] = []
    if (this.batchStopped) parts.push('已停止')
    if (saved) parts.push(`已保存 ${saved} 份`)
    if (this.batchReady) parts.push(`${this.batchReady} 份待保存`)
    if (waiting) parts.push(`${waiting} 份附件未下载`)
    if (this.batchChapters.length) parts.push(`${this.batchChapters.length} 个小节待读取`)
    this.batchMessage = parts.length ? parts.join('，') : '所选小节没有附件'
  }

  private async saveBatch(): Promise<void> {
    if (this.batchWorking || !this.batchReady) return
    this.batchWorking = true
    this.batchMessage = '请选择保存位置'
    const files = this.batchFiles.filter((file: BatchAttachment): boolean => !!file.path)
    let failure = ''
    try {
      const dialog = new picker.DocumentViewPicker(this.context())
      const targets = await dialog.save({ newFileNames: files.map((file: BatchAttachment): string => file.name) })
      if (targets.length && targets.length !== files.length) {
        failure = '系统返回的文件数量不符，请重新选择位置'
      } else {
        for (let i = 0; i < targets.length; i++) {
          const file = files[i]
          try {
            await this.writeSavedFile(file.path, targets[i])
            try { fs.unlinkSync(file.path) } catch {}
            file.path = ''
            file.saved = true
          } catch {
            failure = '有文件保存失败，请重试'
          }
        }
      }
    } catch (error) {
      if ((error as BusinessError).code !== 13900042) failure = '无法保存，请重新选择位置'
    } finally {
      this.batchWorking = false
      this.updateBatchSummary()
      if (failure) this.batchMessage += '。' + failure
      if (!this.batchReady && !this.batchPending) this.closeBatch()
    }
  }

  private closeBatch(): void {
    try { fs.rmdirSync(this.batchFolder) } catch {}
    this.batchFolder = ''
    this.transfer = this.batchReady || this.batchPending ? '' : this.batchMessage
    this.batchActive = false
    this.batchChapters = []
    this.batchFiles = []
    this.batchUsedNames.clear()
    this.batchFormat = undefined
    this.batchReady = 0
    this.batchPending = 0
    this.batchMessage = ''
  }

  onBackPress(): boolean {
    if (this.pdfTitle) {
      this.closePdf()
      return true
    }
    if (this.batchActive) {
      if (this.batchCanStop) this.stopBatch()
      return true
    }
    if (this.login || this.level === 0) return false
    if (this.selecting) {
      this.exitSelection()
      return true
    }
    if (this.busy && this.previewRequested()) {
      this.attachmentAction = AttachmentAction.Dismissed
      this.transfer = ''
    }
    this.stopRead()
    this.notice = ''
    this.level--
    return true
  }

  private courseColumns(): number {
    return this.catalogWidth >= 900 ? 4 : this.catalogWidth >= 620 ? 3 : 2
  }

  private toggleGroup(key: string): void {
    this.collapsedGroups = this.collapsedGroups.includes(key)
      ? this.collapsedGroups.filter((group: string): boolean => group !== key)
      : this.collapsedGroups.concat(key)
  }

  @Builder
  courseMetadata(line: string, maxLines: number = 1) {
    Text(line).fontSize(12).fontColor($r('app.color.course_muted')).maxLines(maxLines)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  @Builder
  courseCards() {
    List({ space: 14 }) {
      ForEach(this.courses, (row: CourseRow) => {
        ListItem() {
          Column() {
            Stack({ alignContent: Alignment.Bottom }) {
              CourseCover({ sourceUrl: row.cover ?? '' })
              if ((row.progressTotal ?? 0) > 0) {
                Row({ space: 6 }) {
                  Text(`${row.progressDone ?? 0}/${row.progressTotal}`).fontSize(12).fontWeight(FontWeight.Medium)
                    .fontColor(Color.White).maxLines(1)
                  Progress({ value: row.progressDone ?? 0, total: row.progressTotal ?? 1, type: ProgressType.Linear })
                    .layoutWeight(1).color('#66C6FF').backgroundColor('#668BABB6').style({ strokeWidth: 4 })
                    .accessibilityLevel('no')
                  if ((this.catalogWidth - 12 * (this.courseColumns() - 1)) / this.courseColumns() >= 184) {
                    Text(`${Math.floor((row.progressDone ?? 0) * 100 / (row.progressTotal ?? 1))}%`)
                      .fontSize(12).fontColor(Color.White)
                  }
                }.width('100%').padding({ left: 9, right: 9, top: 5, bottom: 5 }).backgroundColor('#DE152C38')
                  .accessibilityText(`已完成 ${row.progressDone ?? 0} 个任务点，共 ${row.progressTotal} 个`)
              }
            }.width('100%').aspectRatio(1.8).clip(true)
            Column({ space: 4 }) {
              Text(row.name).fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('app.color.course_text'))
                .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              if (row.description) this.courseMetadata(row.description)
              if (row.teacher) this.courseMetadata(row.teacher)
              if (row.dates) this.courseMetadata(row.dates, 2)
            }.width('100%').alignItems(HorizontalAlign.Start).padding({ left: 10, right: 10, top: 10, bottom: 12 })
          }.width('100%').backgroundColor($r('app.color.course_card')).borderRadius(14).clip(true)
            .border({ width: 1, color: $r('app.color.catalog_line') }).onClick(() => this.select(row))
        }
      }, (row: CourseRow): string => row.key)
    }.layoutWeight(1).width('100%').lanes(this.courseColumns(), 12).scrollBar(BarState.Off)
      .onAreaChange((_old: Area, area: Area) => {
        const measured = Number(area.width)
        if (measured > 0 && measured !== this.catalogWidth) this.catalogWidth = measured
      })
      .visibility(this.level === 0 ? Visibility.Visible : Visibility.None)
  }

  @Builder
  chapterConnector() {
    Row() {
      Column().width(1).height('100%').border({ width: { left: 1 }, style: BorderStyle.Dashed,
        color: $r('app.color.catalog_connector') })
    }.height('100%').padding({ left: 28 }).hitTestBehavior(HitTestMode.None)
      .accessibilityLevel('no-hide-descendants')
  }

  @Builder
  selectionMark(key: string) {
    Text(this.selectedKeys.includes(key) ? '✓' : '').fontSize(16).fontWeight(FontWeight.Bold)
      .textAlign(TextAlign.Center).width(24).height(24).borderRadius(6)
      .fontColor(Color.White)
      .backgroundColor(this.selectedKeys.includes(key) ? $r('app.color.course_action') : Color.Transparent)
      .border({ width: 1, color: this.selectedKeys.includes(key) ?
        $r('app.color.course_action') : $r('app.color.course_muted') })
      .accessibilityLevel('no')
  }

  @Builder
  selectionEntry() {
    if (this.level > 0 && !this.batchActive && this.selectableRows().length > 0) {
      Button(this.selecting ? '取消' : '多选').fontSize(14).fontColor($r('app.color.course_back_text'))
        .backgroundColor($r('app.color.course_back_bg')).enabled(!this.busy && !this.loading)
        .onClick(() => {
          if (this.selecting) this.exitSelection()
          else this.selecting = true
        })
    }
  }

  @Builder
  batchControls() {
    if (this.selecting) {
      Row({ space: 12 }) {
        Button(this.selectedKeys.length === this.selectableRows().length ? '取消全选' : '全选')
          .fontSize(14).fontColor($r('app.color.course_back_text')).backgroundColor($r('app.color.course_back_bg'))
          .onClick(() => this.toggleAll())
        Blank()
        Button(`下载（${this.selectedKeys.length}）`).fontSize(14).fontColor(Color.White)
          .backgroundColor($r('app.color.course_action')).enabled(!!this.selectedKeys.length)
          .onClick(() => this.startBatch())
      }.width('100%').padding({ top: 6 })
    } else if (this.batchActive) {
      Column({ space: 8 }) {
        Text(this.batchMessage).fontSize(14).fontColor($r('app.color.course_text')).width('100%')
        if (this.transfer) {
          Text(this.transfer).fontSize(14).fontColor($r('app.color.course_muted')).width('100%')
        }
        Row({ space: 8 }) {
          if (this.batchCanStop) {
            Button('停止').fontSize(14).fontColor($r('app.color.course_back_text'))
              .backgroundColor($r('app.color.course_back_bg')).onClick(() => this.stopBatch())
          } else if (!this.batchWorking) {
            Button(this.batchReady || this.batchPending ? '放弃' : '完成').fontSize(14)
              .fontColor($r('app.color.course_back_text')).backgroundColor($r('app.color.course_back_bg'))
              .onClick(() => this.closeBatch())
            Blank()
            if (this.batchPending) {
              Button(this.batchStopped ? '继续下载' : '重试失败项').fontSize(14)
                .fontColor($r('app.color.course_back_text')).backgroundColor($r('app.color.course_back_bg'))
                .onClick(() => { void this.runBatch() })
            }
            if (this.batchReady) {
              Button('保存到文件').fontSize(14).fontColor(Color.White).backgroundColor($r('app.color.course_action'))
                .onClick(() => { void this.saveBatch() })
            }
          }
        }.width('100%')
      }.width('100%').padding({ top: 8 })
    }
  }

  @Builder
  chapterDirectory() {
    List({ space: 0 }) {
      ForEach(this.chapters.filter((section: CourseRow): boolean =>
        !section.groupKey || !this.collapsedGroups.includes(section.groupKey)), (row: CourseRow) => {
        ListItem() {
          if (row.heading) {
            Row({ space: 12 }) {
              SymbolGlyph(this.collapsedGroups.includes(row.key) ? $r('sys.symbol.chevron_forward') :
                $r('sys.symbol.chevron_down')).fontSize(16).fontColor([$r('app.color.catalog_accent')])
                .accessibilityLevel('no')
              Text(row.name).fontSize(16).fontWeight(FontWeight.Bold).fontColor($r('app.color.course_text'))
                .layoutWeight(1).padding({ top: 11, bottom: 11 })
            }.width('100%').constraintSize({ minHeight: 48 }).padding({ left: 14, right: 14 })
              .backgroundColor($r('app.color.catalog_group')).borderRadius(10)
              .accessibilityText(`${row.name}，${this.collapsedGroups.includes(row.key) ? '已收起' : '已展开'}`)
              .onClick(() => this.toggleGroup(row.key))
          } else {
            Row({ space: 10 }) {
              if (this.selecting && this.canSelect(row)) {
                this.selectionMark(row.key)
              } else {
                Text(this.chapterMarker(row)).fontSize(12).fontWeight(FontWeight.Bold).textAlign(TextAlign.Center)
                  .width(28).height(28).borderRadius(14).backgroundColor(this.chapterMarkerBackground(row))
                  .fontColor(this.chapterMarkerText(row)).accessibilityLevel('no')
              }
              Text(row.name).fontSize(16).layoutWeight(1).padding({ top: 13, bottom: 13 })
                .fontColor(row.locked ? $r('app.color.course_muted') : $r('app.color.course_text'))
              if (row.locked) {
                Text('未开放').fontSize(12).fontColor($r('app.color.course_muted'))
              }
            }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 14, right: 14 })
              .background(this.chapterConnector, { align: Alignment.Start })
              .accessibilityText(this.chapterAccessibleText(row) + (this.selecting && this.canSelect(row) ?
                (this.selectedKeys.includes(row.key) ? '，已选' : '，未选') : ''))
              .enabled(!row.locked && !this.batchActive).onClick(() => this.select(row))
          }
        }
      }, (row: CourseRow): string => row.key)
    }.layoutWeight(1).width('100%').constraintSize({ maxWidth: 760 }).scrollBar(BarState.Off)
      .visibility(this.level === 1 ? Visibility.Visible : Visibility.None)
  }

  private chapterMarker(row: CourseRow): string {
    if (row.locked || (!row.taskDone && row.taskCount === undefined)) return '•'
    return row.taskDone ? '✓' : `${row.taskCount}`
  }

  private chapterMarkerBackground(row: CourseRow): Resource {
    if (row.locked || (!row.taskDone && row.taskCount === undefined)) return $r('app.color.catalog_group')
    return row.taskDone ? $r('app.color.catalog_complete_bg') : $r('app.color.catalog_tasks_bg')
  }

  private chapterMarkerText(row: CourseRow): Resource {
    if (row.locked || (!row.taskDone && row.taskCount === undefined)) return $r('app.color.course_muted')
    return row.taskDone ? $r('app.color.catalog_complete_text') : $r('app.color.catalog_tasks_text')
  }

  private chapterAccessibleText(row: CourseRow): string {
    if (row.locked) return `${row.name}，未开放`
    if (row.taskDone) return `${row.name}，任务点已完成`
    return row.taskCount !== undefined ? `${row.name}，待完成任务点 ${row.taskCount} 个` : row.name
  }

  @Builder
  attachmentRows() {
    List({space: 6}) {
      ForEach(this.files, (row: CourseRow) => {
        ListItem() {
          if (this.selecting && this.canSelect(row)) {
            Row({ space: 12 }) {
              this.selectionMark(row.key)
              Text(row.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.course_text'))
                .layoutWeight(1)
            }.width('100%').padding(16).backgroundColor($r('app.color.course_card')).borderRadius(12)
              .accessibilityText(row.name + (this.selectedKeys.includes(row.key) ? '，已选' : '，未选'))
              .onClick(() => this.toggleSelection(row))
          } else if (!row.locked && !row.heading && !this.selecting) {
            Column({ space: 8 }) {
              Text(row.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.course_text'))
              Row({ space: 8 }) {
                Button('预览').fontSize(14).fontColor(Color.White).backgroundColor($r('app.color.course_action'))
                  .enabled(!this.busy && !this.batchActive).onClick(() => this.select(row, !!row.pdfOption, AttachmentAction.Preview))
                Button(row.pdfOption ? (/\.pptx$/i.test(row.name) ? '下载 PPTX' : '下载 PPT') : '下载')
                  .fontSize(14).fontColor($r('app.color.course_back_text')).backgroundColor($r('app.color.course_back_bg'))
                  .enabled(!this.busy && !this.batchActive).onClick(() => this.select(row))
                if (row.pdfOption) {
                  Button('下载 PDF').fontSize(14).fontColor($r('app.color.course_back_text')).backgroundColor($r('app.color.course_back_bg'))
                    .enabled(!this.busy && !this.batchActive).onClick(() => this.select(row, true))
                }
              }
            }.width('100%').padding(16).alignItems(HorizontalAlign.Start).backgroundColor($r('app.color.course_card')).borderRadius(12)
          } else {
            Row({space: 12}) {
              Text(row.name).fontSize(16).fontWeight(row.heading ? FontWeight.Bold : FontWeight.Medium)
                .fontColor(row.locked ? $r('app.color.course_muted') : $r('app.color.course_text')).layoutWeight(1)
              if (row.locked) {
                Text('未开放').fontSize(14).fontColor($r('app.color.course_muted'))
              } else if (!row.heading) {
                Text('›').fontSize(22).fontColor($r('app.color.course_muted'))
              }
            }.width('100%').padding(16).backgroundColor(row.heading ? $r('app.color.course_page') : $r('app.color.course_card')).borderRadius(12)
          }
        }
      }, (row: CourseRow): string => row.key)
    }.layoutWeight(1).width('100%').visibility(this.level === 2 ? Visibility.Visible : Visibility.None)
  }

  build() {
    Stack() {
      Column() {
        if (this.login) {
          Row({ space: 8 }) {
            Button(this.batchActive ? '登录完成，继续下载' : '登录完成，进入课程').fontSize(14)
              .fontColor(Color.White).backgroundColor($r('app.color.course_action')).onClick(() => this.resumeCourses())
            if (this.batchCanStop) {
              Button('停止').fontSize(14).fontColor($r('app.color.course_back_text'))
                .backgroundColor($r('app.color.course_back_bg')).onClick(() => this.stopBatch())
            }
          }
        }
        Web({ src: HOME, controller: this.browser })
        .javaScriptAccess(true).domStorageAccess(true).fileAccess(false)
        .multiWindowAccess(true)
        .onWindowNew((event: OnWindowNewEvent) => {
          if (OFFICIAL.test(event.targetUrl) || (this.login && /^https:\/\//i.test(event.targetUrl)))
            this.browser.loadUrl(event.targetUrl)
        })
        .onControllerAttached(() => { this.setupDownloads(); this.armTimeout() })
        .onPageEnd((event) => { if (event) this.loaded(event.url) })
        .width('100%').layoutWeight(1)
      }.width('100%').height('100%').opacity(this.login ? 1 : 0).hitTestBehavior(this.login ? HitTestMode.Default : HitTestMode.None)
        .accessibilityLevel(this.login ? 'auto' : 'no-hide-descendants')
      if (!this.login) {
        Column({space: 10}) {
          if (this.level === 1) {
            Row({ space: 12 }) {
              Button('返回').fontSize(14).fontColor($r('app.color.course_back_text'))
                .backgroundColor($r('app.color.course_back_bg')).enabled(!this.batchActive).onClick(() => this.onBackPress())
              Text(this.courseName).fontSize(22).fontWeight(FontWeight.Bold).fontColor($r('app.color.course_text'))
                .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
              this.selectionEntry()
            }.width('100%')
            if (this.chapters.length > 0) {
              Text('目录').fontSize(12).fontWeight(FontWeight.Medium).fontColor($r('app.color.course_muted'))
            }
          } else {
            if (this.level === 2) {
              Row({ space: 12 }) {
                Button('返回').fontSize(14).fontColor($r('app.color.course_back_text'))
                  .backgroundColor($r('app.color.course_back_bg')).enabled(!this.batchActive).onClick(() => this.onBackPress())
                Blank()
                this.selectionEntry()
              }.width('100%')
            }
            Text(this.level === 0 ? '我的课程' : this.chapterName)
              .fontSize(22).fontWeight(FontWeight.Bold).fontColor($r('app.color.course_text')).maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          if (this.transfer && !this.batchActive) { Text(this.transfer).fontSize(14).fontColor($r('app.color.course_text')) }
          if (this.loading && !this.batchActive) {
            LoadingProgress().width(26).height(26)
          } else if (this.notice && !this.batchActive) {
            Text(this.notice).fontSize(16).fontColor($r('app.color.course_text'))
            Button('重试').fontSize(14).fontColor(Color.White).backgroundColor($r('app.color.course_action')).onClick(() => this.reload())
          } else if ((this.level === 0 && !this.courses.length) || (this.level === 1 && !this.chapters.length) ||
            (this.level === 2 && !this.files.length)) {
            Text(this.level === 0 ? '暂无课程' : this.level === 1 ? '暂无章节' : '本节没有附件').fontSize(16).fontColor($r('app.color.course_text'))
          }
          this.courseCards()
          this.chapterDirectory()
          this.attachmentRows()
          this.batchControls()
        }.width('100%').height('100%').padding(16).alignItems(HorizontalAlign.Start).backgroundColor($r('app.color.course_page'))
          .visibility(this.pdfTitle ? Visibility.Hidden : Visibility.Visible)
      }
      if (this.pdfTitle) {
        Column() {
          Row({ space: 12 }) {
            Button('返回').fontSize(14).fontColor($r('app.color.course_back_text'))
              .backgroundColor($r('app.color.course_back_bg')).onClick(() => this.closePdf())
            Text(this.pdfTitle).fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.course_text'))
              .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
          }.width('100%').padding(16)
          Web({ src: this.pdfCachePath, controller: this.pdfBrowser })
            .fileAccess(true)
            .domStorageAccess(true)
            .blockNetwork(true)
            .onDownloadStart(() => this.pdfPreviewFailed())
            .onErrorReceive((event) => {
              if (event?.request.isMainFrame()) this.pdfPreviewFailed()
            })
            .width('100%').layoutWeight(1)
        }.width('100%').height('100%').backgroundColor($r('app.color.course_page'))
      }
    }.width('100%').height('100%')
  }
}




