import { webview } from '@kit.ArkWeb'
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit'
import { filePreview } from '@kit.PreviewKit'
import { util } from '@kit.ArkTS'
import { common } from '@kit.AbilityKit'
import { rcp } from '@kit.RemoteCommunicationKit'
import { BusinessError } from '@kit.BasicServicesKit'

const HOME = 'https://mooc2-ans.chaoxing.com/mooc2-ans/visit/interaction'
const LOGIN = 'https://passport2.chaoxing.com/login?refer=' + encodeURIComponent(HOME)
const OFFICIAL = /^https:\/\/(?:[a-z0-9-]+\.)*(?:chaoxing|xueyinonline)\.com(?:\/|$)/i
const AUTH = /^https:\/\/passport2[^.]*\.chaoxing\.com\//i
const COURSE_HOME = /^https:\/\/mooc2-ans\.chaoxing\.com\/mooc2-ans\/visit\/interaction\/?(?:[?#]|$)/i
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
}
interface ReaderResult {
  items: CourseRow[]
  frames: string[]
  failed: number
  auth: boolean
}

enum AttachmentAction {
  Save,
  Preview,
  Dismissed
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
  private attachmentAction: AttachmentAction = AttachmentAction.Save
  private pdfBrowser: webview.WebviewController = new webview.WebviewController()
  private pdfCachePath: string = ''
  @State level: number = 0
  @State login: boolean = false
  @State busy: boolean = false
  @State loading: boolean = true
  @State courses: CourseRow[] = []
  @State chapters: CourseRow[] = []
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
    try { this.browser.loadUrl(url) } catch { this.stopRead(); this.notice = '无法打开，请重试' }
  }

  private reload(): void {
    this.queue = []
    this.visited.clear()
    this.failures = 0
    if (this.level === 2) this.files = []
    this.navigate(this.level === 0 ? HOME : this.level === 1 ? this.currentCourse : this.currentChapter)
  }

  private resumeCourses(): void {
    this.login = false
    this.reload()
  }

  private async loaded(url: string): Promise<void> {
    if (AUTH.test(url) || (this.login && !OFFICIAL.test(url))) {
      this.stopRead()
      this.login = true
      return
    }
    if (!OFFICIAL.test(url)) return
    if (this.login) {
      if (!COURSE_HOME.test(url)) return
      if (this.level !== 0) { this.resumeCourses(); return }
      this.login = false
      this.target = HOME
      this.loading = true
      this.armTimeout()
    }
    if (!this.loading || (url.split('#')[0] !== this.target.split('#')[0] &&
      !(this.target === HOME && COURSE_HOME.test(url)))) return
    const round = ++this.generation
    try {
      const script = this.context().resourceManager.getRawFileContentSync(this.level === 2 ? 'scan.js' : 'catalog.js')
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
            this.browser.loadUrl(LOGIN)
            return
          }
          this.failures += data.failed
          if (this.level === 0) this.courses = data.items
          else if (this.level === 1) this.chapters = data.items
          else {
            const keys = new Set<string>(this.files.map((item: CourseRow): string => item.key))
            this.files = this.files.concat(data.items.filter((item: CourseRow): boolean => !keys.has(item.key)))
            this.visited.add(url)
            for (const frame of data.frames) {
              if (OFFICIAL.test(frame) && !this.visited.has(frame) && !this.queue.includes(frame)) this.queue.push(frame)
            }
            const next = this.queue.shift()
            if (next) { this.navigate(next); return }
          }
          this.stopRead()
          this.notice = this.failures ? '部分内容读取失败' : ''
          return
        }
        await new Promise<void>((done: () => void) => { setTimeout(done, 200) })
      }
    } catch {
      if (round === this.generation) { this.stopRead(); this.notice = '读取失败，请重试' }
    }
  }

  private clearTransfer(message: string): void {
    clearTimeout(this.connectTimer)
    if (this.tempFile) {
      try { fs.unlinkSync(this.tempFile) } catch {}
    }
    this.tempFile = ''
    this.activeId = ''
    this.requestedName = ''
    this.requestedUrl = ''
    this.alternatives = []
    this.nativeTransfer = false
    this.busy = false
    this.transfer = message
  }

  private async exportFile(): Promise<void> {
    let message = '未保存文件'
    try {
      const dialog = new picker.DocumentViewPicker(this.context())
      const name = (this.requestedName || '章节附件')
        .replace(/[\\/:*?"<>|\u0000-\u001f]/g, '_')
      this.transfer = '请选择保存位置'
      const targets = await dialog.save({ newFileNames: [name] })
      if (targets.length) {
        const output = await fs.open(targets[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
        try { await fs.copyFile(this.tempFile, output.fd) } finally { await fs.close(output) }
        message = '已保存 ' + name
      }
    } catch (error) { message = '保存失败，请重新选择位置（' + (error as BusinessError).code + '）' }
    finally { this.clearTransfer(message) }
  }

  private async finishAttachment(): Promise<void> {
    if (this.attachmentAction === AttachmentAction.Save) {
      await this.exportFile()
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
    let failure = '未能取得附件'
    while (this.requestedUrl && this.attachmentAction !== AttachmentAction.Dismissed) {
      if (this.tempFile) {
        try { fs.unlinkSync(this.tempFile) } catch {}
      }
      this.tempFile = this.context().cacheDir + '/attachment-' + Date.now()
      this.transfer = '正在重新连接…'
      try {
        failure = await this.fetchFile()
      } catch (error) {
        failure = '网络请求失败（' + (error as BusinessError).code + '）'
      }
      if (!failure) {
        await this.finishAttachment()
        return
      }
      const next = this.alternatives.shift()
      if (!next) break
      this.requestedUrl = next
      this.requestedName = this.originalName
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
        transfer: { autoRedirect: true },
        tracing: { httpEventsHandler: { onDownloadProgress: (total: number, received: number): void => {
          if (total > 0 && this.attachmentAction !== AttachmentAction.Dismissed)
            this.transfer = '正在下载 ' + Math.floor(received * 100 / total) + '%'
        } } }
      }
      request.destination = { kind: 'file', file: this.tempFile }
      const response = await session.fetch(request)
      if (response.statusCode !== 200) {
        return '文件服务器返回 ' + response.statusCode
      }
      return this.checkFile()
    } finally { session.close() }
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
      if (/text\/html/i.test(item.getMimeType())) {
        item.cancel()
        this.retryDownload()
        return
      }
      clearTimeout(this.connectTimer)
      this.activeId = item.getGuid()
      this.tempFile = this.context().cacheDir + '/course-' + this.activeId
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
      if (this.checkFile()) this.retryDownload()
      else this.finishAttachment()
    })
    try { this.browser.setDownloadDelegate(this.downloads) } catch { this.transfer = '下载组件初始化失败，请重新打开应用' }
  }

  private select(row: CourseRow, asPdf: boolean = false, action: AttachmentAction = AttachmentAction.Save): void {
    if (row.locked || row.heading) return
    if (this.level === 2) {
      const url = asPdf ? row.pdfOption || '' : row.url
      if (this.busy || !/^https:\/\//i.test(url)) return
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
      return
    }
    if (!OFFICIAL.test(row.url)) return
    if (this.level === 0) {
      this.courseName = row.name
      this.currentCourse = row.url
      this.chapters = []
    } else {
      this.chapterName = row.name
      this.currentChapter = row.url
    }
    this.level++
    this.reload()
  }

  onBackPress(): boolean {
    if (this.pdfTitle) {
      this.closePdf()
      return true
    }
    if (this.login || this.level === 0) return false
    if (this.busy && this.previewRequested()) {
      this.attachmentAction = AttachmentAction.Dismissed
      this.transfer = ''
    }
    this.stopRead()
    this.notice = ''
    this.level--
    return true
  }

  @Builder
  rows(depth: number) {
    List({space: 6}) {
      ForEach(depth === 0 ? this.courses : depth === 1 ? this.chapters : this.files, (row: CourseRow) => {
        ListItem() {
          if (depth === 2 && !row.locked && !row.heading) {
            Column({ space: 8 }) {
              Text(row.name).fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.course_text'))
              Row({ space: 8 }) {
                Button('预览').fontSize(14).fontColor(Color.White).backgroundColor($r('app.color.course_action'))
                  .enabled(!this.busy).onClick(() => this.select(row, !!row.pdfOption, AttachmentAction.Preview))
                Button(row.pdfOption ? (/\.pptx$/i.test(row.name) ? '下载 PPTX' : '下载 PPT') : '下载')
                  .fontSize(14).fontColor($r('app.color.course_back_text')).backgroundColor($r('app.color.course_back_bg'))
                  .enabled(!this.busy).onClick(() => this.select(row))
                if (row.pdfOption) {
                  Button('下载 PDF').fontSize(14).fontColor($r('app.color.course_back_text')).backgroundColor($r('app.color.course_back_bg'))
                    .enabled(!this.busy).onClick(() => this.select(row, true))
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
              .onClick(() => { if (depth !== 2) this.select(row) })
          }
        }
      }, (row: CourseRow): string => row.key)
    }.layoutWeight(1).width('100%').visibility(this.level === depth ? Visibility.Visible : Visibility.None)
  }

  build() {
    Stack() {
      Column() {
        if (this.login) {
          Button('登录完成，进入课程').fontSize(14).fontColor(Color.White).backgroundColor($r('app.color.course_action')).onClick(() => this.resumeCourses())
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
          if (this.level > 0) {
            Button('返回').fontSize(14).fontColor($r('app.color.course_back_text')).backgroundColor($r('app.color.course_back_bg'))
              .onClick(() => this.onBackPress())
          }
          Text(this.level === 0 ? '我的课程' : this.level === 1 ? this.courseName : this.chapterName)
            .fontSize(22).fontWeight(FontWeight.Bold).fontColor($r('app.color.course_text')).maxLines(2).textOverflow({overflow: TextOverflow.Ellipsis})
          if (this.transfer) { Text(this.transfer).fontSize(14).fontColor($r('app.color.course_text')) }
          if (this.loading) {
            LoadingProgress().width(26).height(26)
          } else if (this.notice) {
            Text(this.notice).fontSize(16).fontColor($r('app.color.course_text'))
            Button('重试').fontSize(14).fontColor(Color.White).backgroundColor($r('app.color.course_action')).onClick(() => this.reload())
          } else if ((this.level === 0 && !this.courses.length) || (this.level === 1 && !this.chapters.length) ||
            (this.level === 2 && !this.files.length)) {
            Text(this.level === 0 ? '暂无课程' : this.level === 1 ? '暂无章节' : '本节没有附件').fontSize(16).fontColor($r('app.color.course_text'))
          }
          this.rows(0)
          this.rows(1)
          this.rows(2)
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




