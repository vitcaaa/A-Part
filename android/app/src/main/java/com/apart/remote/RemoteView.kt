package com.apart.remote

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PointF
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.SurfaceTexture
import android.os.SystemClock
import android.text.InputType
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import android.view.TextureView
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.widget.FrameLayout
import java.nio.ByteBuffer
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

@SuppressLint("ViewConstructor")
class RemoteView(context: Context, private val session: Session) : FrameLayout(context), TextureView.SurfaceTextureListener {
    var mode = MouseMode.Trackpad
    var speed = 1f

    private val dp = resources.displayMetrics.density
    private val texture = TextureView(context)
    private val cursorLayer = Overlay()

    private var frameW = 0
    private var frameH = 0
    private var video = true
    @Volatile private var announced = Triple(0, 0, true)

    private var zoom = 1f
    private var originX = 0f
    private var originY = 0f

    private val cursor = PointF(200f, 200f)
    private var cursorShape = 0
    private var cursorVisible = true
    private var lastLocalMove = 0L

    init {
        setBackgroundColor(Color.BLACK)
        isFocusable = true
        isFocusableInTouchMode = true
        defaultFocusHighlightEnabled = false
        texture.surfaceTextureListener = this
        addView(texture, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(cursorLayer, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        session.view = this
    }

    fun tick() { performHapticFeedback(HapticFeedbackConstants.LONG_PRESS) }

    fun release() {
        if (session.view === this) session.view = null
        session.decoder.release()
    }

    private var surface: Surface? = null

    override fun onSurfaceTextureAvailable(t: SurfaceTexture, w: Int, h: Int) {
        surface = Surface(t).also(session.decoder::setSurface)
    }
    override fun onSurfaceTextureSizeChanged(t: SurfaceTexture, w: Int, h: Int) = Unit
    override fun onSurfaceTextureUpdated(t: SurfaceTexture) = Unit
    override fun onSurfaceTextureDestroyed(t: SurfaceTexture): Boolean {
        session.decoder.setSurface(null)
        surface?.release()
        surface = null
        return true
    }

    private fun announce(w: Int, h: Int, isVideo: Boolean) {
        val now = Triple(w, h, isVideo)
        if (now == announced) return
        announced = now
        post { applyFrame(w, h, isVideo) }
    }

    fun showVideo(w: Int, h: Int) = announce(w, h, true)

    fun showTiles(w: Int, h: Int, count: Int, data: ByteBuffer) {
        if (w == 0 || h == 0) return
        cursorLayer.drawTiles(w, h, count, data)
        announce(w, h, false)
        cursorLayer.postInvalidateOnAnimation()
    }

    private fun applyFrame(w: Int, h: Int, isVideo: Boolean) {
        video = isVideo
        if (w != frameW || h != frameH) {
            if (frameW > 0) cursor.set(cursor.x * w / frameW, cursor.y * h / frameH)
            frameW = w
            frameH = h
            zoom = 1f
        }
        relayout()
    }

    fun setRemoteCursor(x: Int, y: Int, shape: Int, visible: Boolean) {
        if (SystemClock.uptimeMillis() - lastLocalMove > 300) cursor.set(x.toFloat(), y.toFloat())
        cursorShape = shape
        cursorVisible = visible
        cursorLayer.invalidate()
    }

    private val scale get() = if (frameW == 0 || frameH == 0) 1f else min(width.toFloat() / frameW, height.toFloat() / frameH) * zoom

    private fun toFrame(x: Float, y: Float) = PointF((x - originX) / scale, (y - originY) / scale)
    private fun inFrame(p: PointF) = PointF(p.x.coerceIn(0f, max(0f, frameW - 1f)), p.y.coerceIn(0f, max(0f, frameH - 1f)))

    private fun clamp(origin: Float, content: Float, view: Int) =
        if (content <= view) (view - content) / 2 else origin.coerceIn(view - content, 0f)

    private fun relayout() {
        originX = clamp(originX, frameW * scale, width)
        originY = clamp(originY, frameH * scale, height)
        texture.visibility = if (video && frameW > 0) VISIBLE else INVISIBLE
        if (width > 0 && height > 0 && frameW > 0) {
            texture.setTransform(Matrix().apply {
                setScale(frameW * scale / width, frameH * scale / height)
                postTranslate(originX, originY)
            })
            texture.invalidate()
        }
        cursorLayer.invalidate()
    }

    override fun onSizeChanged(w: Int, h: Int, oldW: Int, oldH: Int) {
        super.onSizeChanged(w, h, oldW, oldH)
        systemGestureExclusionRects = listOf(Rect(0, 0, w, h))
        if (oldW > 0 && oldH > 0 && frameW > 0) {
            val oldScale = min(oldW.toFloat() / frameW, oldH.toFloat() / frameH) * zoom
            val cx = (oldW / 2f - originX) / oldScale
            val cy = (oldH / 2f - originY) / oldScale
            originX = w / 2f - cx * scale
            originY = h / 2f - cy * scale
        }
        relayout()
    }

    private inner class Overlay : View(context) {
        private var bitmap: Bitmap? = null
        private val image = Paint(Paint.FILTER_BITMAP_FLAG)
        private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
        private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeJoin = Paint.Join.ROUND
            strokeCap = Paint.Cap.ROUND
        }
        private val arrow = Path().apply {
            moveTo(3f, 2f); lineTo(3f, 32f); lineTo(10.5f, 25f); lineTo(15.5f, 36.5f); lineTo(20.5f, 34.5f); lineTo(15.5f, 23f); lineTo(25f, 23f); close()
        }
        private val beam = Path().apply {
            moveTo(13f, 4f); lineTo(27f, 4f); moveTo(20f, 4f); lineTo(20f, 36f); moveTo(13f, 36f); lineTo(27f, 36f)
        }

        fun drawTiles(w: Int, h: Int, count: Int, data: ByteBuffer) = synchronized(this) {
            val target = bitmap?.takeIf { it.width == w && it.height == h } ?: Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).also { bitmap = it }
            val canvas = Canvas(target)
            repeat(count) {
                val x = data.short.toInt() and 0xFFFF
                val y = data.short.toInt() and 0xFFFF
                data.int
                val size = data.int
                if (size < 0 || size > data.remaining()) return@synchronized
                BitmapFactory.decodeByteArray(data.array(), data.position(), size)?.let { canvas.drawBitmap(it, x.toFloat(), y.toFloat(), null) }
                data.position(data.position() + size)
            }
        }

        override fun onDraw(canvas: Canvas) {
            if (frameW == 0) return
            if (!video) synchronized(this) {
                bitmap?.let { canvas.drawBitmap(it, null, RectF(originX, originY, originX + frameW * scale, originY + frameH * scale), image) }
            }
            if (!cursorVisible) return
            val size = min(34f, 20f * max(1f, sqrt(zoom))) * dp
            val isBeam = cursorShape == 1
            canvas.save()
            canvas.translate(
                originX + cursor.x * scale - size * (if (isBeam) 0.5f else 0.08f),
                originY + cursor.y * scale - size * (if (isBeam) 0.5f else 0.04f),
            )
            canvas.scale(size / 40, size / 40)
            if (isBeam) {
                canvas.drawPath(beam, line.apply { color = Color.WHITE; strokeWidth = 5f })
                canvas.drawPath(beam, line.apply { color = Color.BLACK; strokeWidth = 2.2f })
            } else {
                canvas.drawPath(arrow, fill)
                canvas.drawPath(arrow, line.apply { color = Color.BLACK; strokeWidth = 2f })
            }
            canvas.restore()
        }
    }

    private val slop = ViewConfiguration.get(context).scaledTouchSlop
    private var velocity: VelocityTracker? = null
    private var pointers = 0
    private var moved = false
    private var held = false
    private var pressed = false
    private var startX = 0f
    private var startY = 0f
    private var lastX = 0f
    private var lastY = 0f
    private var startTime = 0L
    private var wheelX = 0f
    private var wheelY = 0f
    private var zooming = false
    private var pinchSpread = 1f
    private var pinchZoom = 1f
    private var pinchAnchor = PointF()

    private val hold = Runnable {
        held = true
        tick()
        if (mode == MouseMode.Touch) {
            moveTo(inFrame(toFrame(startX, startY)))
            session.click(MouseButton.Right)
        } else press(true)
    }

    private fun press(down: Boolean) {
        if (pressed == down) return
        pressed = down
        session.button(MouseButton.Left, down)
    }

    private fun moveLocal(p: PointF) {
        cursor.set(inFrame(p))
        lastLocalMove = SystemClock.uptimeMillis()
        if (zoom > 1.01f && mode == MouseMode.Trackpad) {
            val margin = 70 * dp
            val x = originX + cursor.x * scale
            val y = originY + cursor.y * scale
            if (x < margin) originX += margin - x else if (x > width - margin) originX -= x - (width - margin)
            if (y < margin) originY += margin - y else if (y > height - margin) originY -= y - (height - margin)
            relayout()
        } else cursorLayer.invalidate()
    }

    private fun moveTo(p: PointF) {
        session.moveAbsolute(p.x, p.y)
        moveLocal(p)
    }

    private fun moveBy(dx: Float, dy: Float, accelerate: Boolean) {
        val v = if (accelerate) velocity?.run { computeCurrentVelocity(1000); hypot(xVelocity, yVelocity) / dp } ?: 0f else 0f
        val k = frameW.toFloat() / width * 0.85f * speed * (1 + min(v / 1100, 1.8f))
        session.moveRelative(dx * k, dy * k)
        moveLocal(PointF(cursor.x + dx * k, cursor.y + dy * k))
    }

    private fun centerX(e: MotionEvent) = (e.getX(0) + e.getX(1)) / 2
    private fun centerY(e: MotionEvent) = (e.getY(0) + e.getY(1)) / 2
    private fun spread(e: MotionEvent) = max(1f, hypot(e.getX(0) - e.getX(1), e.getY(0) - e.getY(1)))

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        if (frameW == 0 || width == 0) return true
        velocity?.addMovement(e)
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                velocity = VelocityTracker.obtain().apply { addMovement(e) }
                pointers = 1
                moved = false
                held = false
                zooming = false
                startX = e.x; startY = e.y
                lastX = e.x; lastY = e.y
                startTime = e.eventTime
                postDelayed(hold, 350)
            }
            MotionEvent.ACTION_POINTER_DOWN -> {
                removeCallbacks(hold)
                press(false)
                pointers = max(pointers, e.pointerCount)
                if (e.pointerCount == 2) {
                    startX = centerX(e); startY = centerY(e)
                    lastX = startX; lastY = startY
                    wheelX = 0f; wheelY = 0f
                    pinchSpread = spread(e)
                    pinchZoom = zoom
                    pinchAnchor = toFrame(startX, startY)
                }
            }
            MotionEvent.ACTION_MOVE -> when {
                pointers == 1 -> oneFinger(e)
                pointers == 2 && e.pointerCount == 2 -> twoFingers(e)
            }
            MotionEvent.ACTION_UP -> {
                removeCallbacks(hold)
                press(false)
                if (!moved && !held && e.eventTime - startTime < 500) tap()
                velocity?.recycle()
                velocity = null
            }
            MotionEvent.ACTION_CANCEL -> {
                removeCallbacks(hold)
                press(false)
                velocity?.recycle()
                velocity = null
            }
        }
        return true
    }

    private fun oneFinger(e: MotionEvent) {
        if (held && mode == MouseMode.Touch) return
        if (!moved && !held) {
            if (hypot(e.x - startX, e.y - startY) < slop) return
            moved = true
            removeCallbacks(hold)
            if (mode == MouseMode.Touch) {
                moveTo(inFrame(toFrame(startX, startY)))
                press(true)
            }
            lastX = startX; lastY = startY
        }
        if (mode == MouseMode.Touch) moveTo(inFrame(toFrame(e.x, e.y)))
        else moveBy(e.x - lastX, e.y - lastY, accelerate = !held)
        lastX = e.x; lastY = e.y
    }

    private fun twoFingers(e: MotionEvent) {
        val x = centerX(e)
        val y = centerY(e)
        val ratio = spread(e) / pinchSpread
        if (abs(ratio - 1) > 0.07f && abs(spread(e) - pinchSpread) > slop) {
            zooming = true
            moved = true
        }
        if (!moved && hypot(x - startX, y - startY) < slop) return
        moved = true
        if (zooming) {
            zoom = (pinchZoom * ratio).coerceIn(1f, 8f)
            originX = x - pinchAnchor.x * scale
            originY = y - pinchAnchor.y * scale
            relayout()
        } else {
            wheelY += (y - lastY) / dp * 3
            wheelX -= (x - lastX) / dp * 3
            val dy = wheelY.toInt()
            val dx = wheelX.toInt()
            if (dy != 0 || dx != 0) {
                wheelY -= dy
                wheelX -= dx
                session.wheel(dy, dx)
            }
        }
        lastX = x; lastY = y
    }

    private fun tap() {
        if (pointers > 3) return
        if (mode == MouseMode.Touch && pointers < 3) moveTo(inFrame(toFrame(startX, startY)))
        session.click(MouseButton.entries[pointers - 1])
    }

    override fun onDetachedFromWindow() {
        removeCallbacks(hold)
        press(false)
        super.onDetachedFromWindow()
    }

    override fun onCheckIsTextEditor() = true

    override fun onCreateInputConnection(out: EditorInfo): InputConnection {
        out.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        out.imeOptions = EditorInfo.IME_FLAG_NO_FULLSCREEN or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_ACTION_NONE
        out.initialSelStart = 0
        out.initialSelEnd = 0
        return Typing()
    }

    private inner class Typing : BaseInputConnection(this, false) {
        private var composing = ""

        private fun replace(new: String) {
            val same = composing.commonPrefixWith(new)
            val extra = composing.substring(same.length)
            repeat(extra.codePointCount(0, extra.length)) { session.press(VK.BACK) }
            session.type(new.substring(same.length))
        }

        override fun setComposingText(text: CharSequence, position: Int): Boolean {
            replace(text.toString())
            composing = text.toString()
            return true
        }

        override fun commitText(text: CharSequence, position: Int): Boolean {
            replace(text.toString())
            composing = ""
            return true
        }

        override fun finishComposingText(): Boolean {
            composing = ""
            return true
        }

        override fun deleteSurroundingText(before: Int, after: Int): Boolean {
            repeat(min(before, 200)) { session.press(VK.BACK) }
            repeat(min(after, 200)) { session.press(VK.DEL) }
            return true
        }

        override fun deleteSurroundingTextInCodePoints(before: Int, after: Int) = deleteSurroundingText(before, after)
        override fun setComposingRegion(start: Int, end: Int) = true
        override fun performEditorAction(action: Int): Boolean {
            session.press(VK.ENTER)
            return true
        }

        override fun sendKeyEvent(event: KeyEvent): Boolean {
            val vk = VK.fromAndroid(event.keyCode)
            if (event.action == KeyEvent.ACTION_DOWN) {
                if (vk != null && (event.unicodeChar < 32)) session.press(vk)
                else if (event.unicodeChar != 0) session.type(String(Character.toChars(event.unicodeChar)))
            }
            return true
        }
    }

    override fun onKeyDown(code: Int, event: KeyEvent) = hardware(code, true) || super.onKeyDown(code, event)
    override fun onKeyUp(code: Int, event: KeyEvent) = hardware(code, false) || super.onKeyUp(code, event)
    private fun hardware(code: Int, down: Boolean): Boolean {
        session.key(VK.fromAndroid(code) ?: return false, down)
        return true
    }
}
