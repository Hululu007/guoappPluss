package com.guoapp

import android.app.Activity
import android.content.Context
import android.graphics.Rect
import android.os.Build
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.TextWatcher
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

class TextInputBridge(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "duanju/text_input")
    private val keyboard = activity.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
    private var input: HiddenInput? = null
    private var editing = false
    private var pendingCheck: Runnable? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    start(
                        call.argument<String>("text").orEmpty(),
                        call.argument<Boolean>("search") != false,
                        call.argument<Boolean>("password") == true,
                        call.argument<Boolean>("url") == true,
                        call.argument<Boolean>("multiline") == true,
                        call.argument<Int>("maxLength"),
                    )
                    result.success(null)
                }
                "stop" -> {
                    finish(false)
                    result.success(null)
                }
                // 无 IME 检测：Dart 侧据此改走字母键盘兜底，
                // 不把焦点交给看不见的隐藏输入框困住遥控。
                "available" -> result.success(imeAvailable())
                else -> result.notImplemented()
            }
        }
    }

    /// 是否有能打字的已启用输入法。只装了语音输入之类
    /// （subtype 不是 keyboard）的盒子同样弹不出键盘，
    /// 按无 IME 处理走兜底。
    private fun imeAvailable(): Boolean =
        keyboard.enabledInputMethodList.any { info ->
            info.subtypeCount == 0 ||
                (0 until info.subtypeCount).any {
                    info.getSubtypeAt(it).mode == "keyboard"
                }
        }

    private fun imeVisible(view: View): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return view.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true
        }
        // adjustResize 下键盘弹出会压缩可见区；浮动键盘不压缩，
        // 只在 showSoftInput 已返回 false 时才用这个判断兜底。
        val frame = Rect()
        view.getWindowVisibleDisplayFrame(frame)
        val rootHeight = view.rootView.height
        return rootHeight > 0 && frame.height() < rootHeight * 0.85
    }

    private fun cancelPendingCheck() {
        pendingCheck?.let { input?.removeCallbacks(it) }
        pendingCheck = null
    }

    /// 输入法不可用：不困焦点，通知 Dart 走字母键盘，
    /// 焦点还给 Flutter 视图。
    private fun unavailable() {
        if (!editing) return
        editing = false
        cancelPendingCheck()
        input?.let { keyboard.hideSoftInputFromWindow(it.windowToken, 0) }
        channel.invokeMethod("unavailable", null)
        activity.findViewById<View>(FlutterActivity.FLUTTER_VIEW_ID)?.requestFocus()
    }

    private fun view(): HiddenInput = input ?: HiddenInput(activity).also { view ->
        view.alpha = 0f
        view.background = null
        view.isCursorVisible = false
        view.isSingleLine = true
        view.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) {
                if (editing) channel.invokeMethod("changed", s?.toString().orEmpty())
            }
        })
        view.setOnEditorActionListener { _, action, _ ->
            val submit = action == EditorInfo.IME_ACTION_SEARCH ||
                action == EditorInfo.IME_ACTION_DONE ||
                action == EditorInfo.IME_ACTION_GO
            if (submit) finish(true)
            submit
        }
        view.setOnFocusChangeListener { _, focused -> if (!focused) finish(false) }
        view.onBack = { finish(false) }
        activity.addContentView(view, FrameLayout.LayoutParams(1, 1))
        input = view
    }

    private fun start(
        text: String,
        search: Boolean,
        password: Boolean,
        url: Boolean,
        multiline: Boolean,
        maxLength: Int?,
    ) {
        // 无 IME 时绝不抢焦点：隐藏输入框拿到焦点又弹不出
        // 键盘，遥控按键全被它吞掉，用户只能按返回退出。
        if (!imeAvailable()) {
            channel.invokeMethod("unavailable", null)
            return
        }
        cancelPendingCheck()
        val view = view()
        editing = false
        val allowMultiline = multiline && !password
        view.isSingleLine = !allowMultiline
        view.inputType = InputType.TYPE_CLASS_TEXT or when {
            password -> InputType.TYPE_TEXT_VARIATION_PASSWORD
            allowMultiline -> InputType.TYPE_TEXT_FLAG_MULTI_LINE
            url -> InputType.TYPE_TEXT_VARIATION_URI
            else -> 0
        }
        view.imeOptions = (if (search) EditorInfo.IME_ACTION_SEARCH else EditorInfo.IME_ACTION_DONE) or
            EditorInfo.IME_FLAG_NO_EXTRACT_UI or
            EditorInfo.IME_FLAG_NO_FULLSCREEN
        view.filters = maxLength?.let { arrayOf(InputFilter.LengthFilter(it)) } ?: emptyArray()
        view.setText(text)
        view.setSelection(text.length)
        editing = true
        view.requestFocus()
        if (!keyboard.showSoftInput(view, 0)) {
            // 有 IME 但没弹出来（被禁用/异常）：稍等确认键盘
            // 确实没出现再走兜底，避免误判正常弹出的键盘。
            val check = Runnable {
                pendingCheck = null
                if (editing && !imeVisible(view)) unavailable()
            }
            pendingCheck = check
            view.postDelayed(check, 700)
        }
    }

    private fun finish(submit: Boolean) {
        cancelPendingCheck()
        if (!editing) return
        editing = false
        val view = input ?: return
        keyboard.hideSoftInputFromWindow(view.windowToken, 0)
        channel.invokeMethod("done", mapOf("text" to view.text.toString(), "submit" to submit))
        activity.findViewById<View>(FlutterActivity.FLUTTER_VIEW_ID)?.requestFocus()
    }

    fun dispose() {
        finish(false)
        channel.setMethodCallHandler(null)
        input?.let { (it.parent as? ViewGroup)?.removeView(it) }
        input = null
    }
}

private class HiddenInput(context: Context) : EditText(context) {
    var onBack: (() -> Unit)? = null

    override fun onKeyPreIme(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode != KeyEvent.KEYCODE_BACK) return super.onKeyPreIme(keyCode, event)
        if (event.action == KeyEvent.ACTION_UP) onBack?.invoke()
        return true
    }
}
