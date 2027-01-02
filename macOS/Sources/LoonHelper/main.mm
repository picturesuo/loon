// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Loon Helper: the program every Chromium child process (renderer, GPU, network and the rest) runs. It sits
// in `Loon Helper.app` and its variants beside `Chromium Embedded Framework.framework`, where CEF's loaders look.
// In a renderer it also answers Loon's script calls, reports a document's first text input, hands Loon the links the
// person clicks with ⌥ or ⌥⌘ held, reports and pauses each frame's audio and video for the sidebar, brings a page's
// passkey requests to Loon, and finds and fills each document's sign-in fields for Loon's passwords.

#include <map>
#include <string>

#include "include/cef_app.h"
#include "include/cef_parser.h"
#include "include/cef_sandbox_mac.h"
#include "include/cef_v8.h"
#include "include/wrapper/cef_library_loader.h"

#include "LoonChromiumIPC.h"
#include "LoonPasskeyScript.h"
#include "LoonPasswordScript.h"

namespace {

/// Hands a script's outcome back to the browser process, once.
class ReplyHandler : public CefV8Handler {
   public:
    ReplyHandler(CefRefPtr<CefFrame> frame, int identifier) : frame_(frame), identifier_(identifier) {}

    bool Execute(const CefString &, CefRefPtr<CefV8Value>, const CefV8ValueList &arguments,
                 CefRefPtr<CefV8Value> &, CefString &) override {
        if (sent_ || arguments.size() < 2) return true;
        sent_ = true;
        CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(LOON_IPC_EVALUATE_RESULT);
        CefRefPtr<CefListValue> args = message->GetArgumentList();
        args->SetInt(0, identifier_);
        args->SetBool(1, arguments[0]->IsBool() && arguments[0]->GetBoolValue());
        args->SetString(2, arguments[1]->IsString() ? arguments[1]->GetStringValue() : CefString("null"));
        frame_->SendProcessMessage(PID_BROWSER, message);
        return true;
    }

   private:
    CefRefPtr<CefFrame> frame_;
    int identifier_;
    bool sent_ = false;
    IMPLEMENT_REFCOUNTING(ReplyHandler);
};

/// Tells the browser process that a document received text input, and whether in a password field.
class TextInputHandler : public CefV8Handler {
   public:
    explicit TextInputHandler(CefRefPtr<CefFrame> frame) : frame_(frame) {}

    bool Execute(const CefString &, CefRefPtr<CefV8Value>, const CefV8ValueList &arguments, CefRefPtr<CefV8Value> &,
                 CefString &) override {
        CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(LOON_IPC_TEXT_INPUT);
        message->GetArgumentList()->SetBool(0, !arguments.empty() && arguments[0]->IsBool() && arguments[0]->GetBoolValue());
        frame_->SendProcessMessage(PID_BROWSER, message);
        return true;
    }

   private:
    CefRefPtr<CefFrame> frame_;
    IMPLEMENT_REFCOUNTING(TextInputHandler);
};

/// Tells the browser process about a link the person clicked with ⌥ or ⌥⌘ held: its address and the modifiers.
class LinkClickHandler : public CefV8Handler {
   public:
    explicit LinkClickHandler(CefRefPtr<CefFrame> frame) : frame_(frame) {}

    bool Execute(const CefString &, CefRefPtr<CefV8Value>, const CefV8ValueList &arguments, CefRefPtr<CefV8Value> &,
                 CefString &) override {
        if (arguments.size() < 2 || !arguments[0]->IsString() || !arguments[1]->IsInt()) return true;
        CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(LOON_IPC_LINK_CLICK);
        CefRefPtr<CefListValue> args = message->GetArgumentList();
        args->SetString(0, arguments[0]->GetStringValue());
        args->SetInt(1, arguments[1]->GetIntValue());
        frame_->SendProcessMessage(PID_BROWSER, message);
        return true;
    }

   private:
    CefRefPtr<CefFrame> frame_;
    IMPLEMENT_REFCOUNTING(LinkClickHandler);
};

/// Hands a frame's media report to the browser process: three booleans, or none when the frame's document goes.
class MediaReportHandler : public CefV8Handler {
   public:
    explicit MediaReportHandler(CefRefPtr<CefFrame> frame) : frame_(frame) {}

    bool Execute(const CefString &, CefRefPtr<CefV8Value>, const CefV8ValueList &arguments, CefRefPtr<CefV8Value> &,
                 CefString &) override {
        CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(LOON_IPC_MEDIA);
        CefRefPtr<CefListValue> args = message->GetArgumentList();
        for (size_t index = 0; index < arguments.size() && index < 3; index++) {
            args->SetBool(index, arguments[index]->IsBool() && arguments[index]->GetBoolValue());
        }
        frame_->SendProcessMessage(PID_BROWSER, message);
        return true;
    }

   private:
    CefRefPtr<CefFrame> frame_;
    IMPLEMENT_REFCOUNTING(MediaReportHandler);
};

/// The text input script, Chromium's counterpart of WebKit's `PageSleep.textInputScript`, which says why each of these
/// events counts: `notify` hears the first text a document is given, and the first in a password field.
const char *const kTextInputScript = R"JS(
(function (notify) {
  var entered = false, password = false;
  function typesText(event) {
    var field = event.composedPath()[0];
    return (event.key || '').length === 1 && !event.metaKey && !event.ctrlKey &&
      (field.isContentEditable || /^(input|textarea)$/i.test(field.tagName));
  }
  ['input', 'beforeinput', 'paste', 'drop', 'keydown'].forEach(function (type) {
    addEventListener(type, function (event) {
      if (type === 'keydown' && !typesText(event)) return;
      if (!entered) { entered = true; notify(false); }
      if (!password && event.composedPath()[0].type === 'password') { password = true; notify(true); }
    }, true);
  });
})
)JS";

/// Sends the document's passkey requests to the browser process, with whether the person had just clicked or pressed
/// a key, as `take` says, and the document's origin.
class PasskeyHandler : public CefV8Handler {
   public:
    PasskeyHandler(CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Value> take, const CefString &origin)
        : frame_(frame), take_(take), origin_(origin) {}

    bool Execute(const CefString &, CefRefPtr<CefV8Value>, const CefV8ValueList &arguments,
                 CefRefPtr<CefV8Value> &result, CefString &) override {
        result = CefV8Value::CreateBool(false);
        if (arguments.size() < 2 || !arguments[0]->IsInt()) return true;
        CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(LOON_IPC_PASSKEY);
        CefRefPtr<CefListValue> args = message->GetArgumentList();
        args->SetInt(0, arguments[0]->GetIntValue());
        bool gesture = false;
        if (arguments[1]->IsString()) {
            args->SetString(1, arguments[1]->GetStringValue());
            CefRefPtr<CefV8Value> taken = take_->ExecuteFunction(nullptr, {});
            gesture = taken && taken->IsBool() && taken->GetBoolValue();
        } else {
            // Cancelling uses up no click.
            args->SetNull(1);
        }
        args->SetBool(2, gesture);
        args->SetString(3, origin_);
        frame_->SendProcessMessage(PID_BROWSER, message);
        result = CefV8Value::CreateBool(true);
        return true;
    }

   private:
    CefRefPtr<CefFrame> frame_;
    CefRefPtr<CefV8Value> take_;
    CefString origin_;
    IMPLEMENT_REFCOUNTING(PasskeyHandler);
};

/// Hands what a document's password script reports to the browser process, with the document's origin.
class PasswordHandler : public CefV8Handler {
   public:
    PasswordHandler(CefRefPtr<CefFrame> frame, const CefString &origin) : frame_(frame), origin_(origin) {}

    bool Execute(const CefString &, CefRefPtr<CefV8Value>, const CefV8ValueList &arguments, CefRefPtr<CefV8Value> &,
                 CefString &) override {
        if (arguments.size() < 2 || !arguments[0]->IsString() || !arguments[1]->IsString()) return true;
        CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(LOON_IPC_PASSWORD);
        CefRefPtr<CefListValue> args = message->GetArgumentList();
        args->SetString(0, arguments[0]->GetStringValue());
        args->SetString(1, arguments[1]->GetStringValue());
        args->SetString(2, origin_);
        frame_->SendProcessMessage(PID_BROWSER, message);
        return true;
    }

   private:
    CefRefPtr<CefFrame> frame_;
    CefString origin_;
    IMPLEMENT_REFCOUNTING(PasswordHandler);
};

/// The link script: a click with ⌥ (and nothing else) or ⌥⌘ held on a link to a web page, whose default the page left
/// alone, goes to Loon instead of Chromium, which would download it or open it in a background tab. It listens on the
/// window, after the page's own handlers on the way there, and only to events the person made. A link in a frame
/// counts only when it would load over the whole page or in a new window: Loon's WebKit pages hear only of those.
/// The scripts run in the page's own world, the only one CEF lets an embedder reach, so each keeps the page's
/// classes as they were before the page's scripts ran; a page can still mislead them about itself, never about
/// another page.
const char *const kLinkScript = R"JS(
(function (notify, isTop) {
  var Anchor = HTMLAnchorElement, Area = HTMLAreaElement, SVGAnchor = SVGAElement, Address = URL;
  addEventListener('click', function (event) {
    if (!event.isTrusted || event.defaultPrevented || event.button !== 0 || !event.altKey) return;
    if (!event.metaKey && (event.shiftKey || event.ctrlKey)) return;
    var path = event.composedPath();
    for (var i = 0; i < path.length; i++) {
      var node = path[i];
      var html = node instanceof Anchor || node instanceof Area;
      if (!html && !(node instanceof SVGAnchor)) continue;
      if (!node.hasAttribute('href') || node.hasAttribute('download')) return;
      var base = document.querySelector('base[target]');
      var target = ((html ? node.target : node.target.baseVal) || (base ? base.target : '')).toLowerCase();
      if (!isTop && target !== '_top' && target !== '_blank' && !(target === '_parent' && parent === top)) return;
      var url;
      try { url = new Address(html ? node.href : node.href.baseVal, node.baseURI); } catch (error) { return; }
      if (url.protocol !== 'http:' && url.protocol !== 'https:') return;
      event.preventDefault();
      notify(url.href, (event.shiftKey ? 2 : 0) | (event.ctrlKey ? 4 : 0) | 8 | (event.metaKey ? 128 : 0));
      return;
    }
  }, false);
})
)JS";

/// The media script, Chromium's counterpart of WebKit's `PageMedia.script`: it watches the frame's `<audio>` and
/// `<video>` elements, reports `report(audible, playing, resumable)` whenever that changes and `report()` when the
/// document goes away, and returns the function that pauses or plays them again. Loon mutes a Chromium page through
/// Chromium itself, so the script never mutes an element.
const char *const kMediaScript = R"JS(
(function (report) {
  var Media = HTMLMediaElement, later = setTimeout;
  var heard = new Set();
  var paused = [];
  var last = '';
  var queued = false;
  function elements() {
    var found = new Set(document.querySelectorAll('audio, video'));
    heard.forEach(function (el) { if (el.isConnected) found.add(el); else heard.delete(el); });
    return Array.from(found);
  }
  // Chromium lists no audio tracks, but counts the audio it decoded; it counts none for a call's or a camera's stream.
  function hasAudio(el) {
    var stream = el.srcObject;
    return stream && stream.getAudioTracks ? stream.getAudioTracks().length > 0 : el.webkitAudioDecodedByteCount !== 0;
  }
  function send() {
    queued = false;
    var audible = false, playing = false;
    elements().forEach(function (el) {
      if (el.paused || el.ended) return;
      playing = true;
      if (el.volume > 0 && !el.muted && hasAudio(el)) audible = true;
    });
    paused = paused.filter(function (el) { return el.isConnected && el.paused; });
    var resumable = paused.length > 0;
    var text = [audible, playing, resumable].join();
    if (text === last) return;
    last = text;
    report(audible, playing, resumable);
  }
  function soon() { if (!queued) { queued = true; later(send, 0); } }
  function heardFrom(event) {
    var el = event.target;
    if (!(el instanceof Media)) return;
    heard.add(el);
    if (event.type === 'play') paused = paused.filter(function (other) { return other !== el; });
    soon();
  }
  ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied', 'loadstart', 'loadedmetadata',
   'timeupdate'].forEach(function (type) {  // timeupdate: a clip's audio may be decoded only after it started
    document.addEventListener(type, heardFrom, true);
  });
  addEventListener('pagehide', function (event) { if (!event.persisted) { last = ''; report(); } }, true);
  addEventListener('pageshow', function (event) { if (event.persisted) { last = ''; soon(); } }, true);
  return function (command) {
    if (command === 'pause') {
      elements().forEach(function (el) { if (!el.paused && !el.ended) { el.pause(); paused.push(el); } });
    } else if (command === 'play') {
      var resuming = paused;
      paused = [];
      resuming.forEach(function (el) { if (el.isConnected) el.play().catch(function () {}); });
    }
    soon();
  };
})
)JS";

/// Evaluates `script`, a function expression, in `context` and calls it with `arguments`; its result, or nil.
CefRefPtr<CefV8Value> Install(CefRefPtr<CefV8Context> context, const char *script, const CefV8ValueList &arguments) {
    CefRefPtr<CefV8Value> install;
    CefRefPtr<CefV8Exception> exception;
    if (!context->Eval(script, CefString(), 0, install, exception) || !install || !install->IsFunction()) return nullptr;
    return install->ExecuteFunction(nullptr, arguments);
}

/// The parameter list and argument list for a JSON object's keys, in one order.
bool BindArguments(const CefString &json, std::string &names, std::string &values) {
    CefRefPtr<CefValue> parsed = CefParseJSON(json, JSON_PARSER_RFC);
    if (!parsed || parsed->GetType() != VTYPE_DICTIONARY) return false;
    CefRefPtr<CefDictionaryValue> object = parsed->GetDictionary();
    CefDictionaryValue::KeyList keys;
    object->GetKeys(keys);
    for (const auto &key : keys) {
        CefRefPtr<CefValue> value = object->GetValue(key);
        if (!names.empty()) {
            names += ",";
            values += ",";
        }
        names += key.ToString();
        values += CefWriteJSON(value, JSON_WRITER_DEFAULT).ToString();
    }
    return true;
}

class LoonRendererApp : public CefApp, public CefRenderProcessHandler, public CefLoadHandler {
   public:
    CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }

    // Each script gets its native functions as arguments, never as globals, so the page cannot call them.
    void OnContextCreated(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                          CefRefPtr<CefV8Context> context) override {
        Install(context, kTextInputScript, {CefV8Value::CreateFunction("notify", new TextInputHandler(frame))});
        Install(context, kLinkScript,
                {CefV8Value::CreateFunction("notify", new LinkClickHandler(frame)), CefV8Value::CreateBool(frame->IsMain())});
        CefRefPtr<CefV8Value> command =
            Install(context, kMediaScript, {CefV8Value::CreateFunction("report", new MediaReportHandler(frame))});
        if (command && command->IsFunction()) mediaCommands_[frame->GetIdentifier().ToString()] = command;
        InstallPasswords(frame, context);
    }

    // Not in OnContextCreated: Chromium gives a document `PublicKeyCredential` only after that call. This one still
    // comes before the document's first script.
    void OnLoadStart(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, TransitionType) override {
        if (!frame->IsMain()) return;
        CefRefPtr<CefV8Context> context = frame->GetV8Context();
        if (!context || !context->Enter()) return;
        InstallPasskeys(frame, context);
        context->Exit();
    }

    void OnContextReleased(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context>) override {
        mediaCommands_.erase(frame->GetIdentifier().ToString());
        passkeyAnswers_.erase(frame->GetIdentifier().ToString());
        passwordFills_.erase(frame->GetIdentifier().ToString());
    }

    bool OnProcessMessageReceived(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefProcessId,
                                  CefRefPtr<CefProcessMessage> message) override {
        if (message->GetName() == LOON_IPC_MEDIA_COMMAND) {
            auto found = mediaCommands_.find(frame->GetIdentifier().ToString());
            CefRefPtr<CefV8Context> context = frame->GetV8Context();
            if (found != mediaCommands_.end() && context) {
                found->second->ExecuteFunctionWithContext(
                    context, nullptr, {CefV8Value::CreateString(message->GetArgumentList()->GetString(0))});
            }
            return true;
        }
        if (message->GetName() == LOON_IPC_PASSKEY_ANSWER) {
            auto found = passkeyAnswers_.find(frame->GetIdentifier().ToString());
            CefRefPtr<CefV8Context> context = frame->GetV8Context();
            if (found != passkeyAnswers_.end() && context) {
                CefRefPtr<CefListValue> args = message->GetArgumentList();
                found->second->ExecuteFunctionWithContext(
                    context, nullptr, {CefV8Value::CreateInt(args->GetInt(0)), CefV8Value::CreateString(args->GetString(1))});
            }
            return true;
        }
        if (message->GetName() == LOON_IPC_PASSWORD_FILL) {
            auto found = passwordFills_.find(frame->GetIdentifier().ToString());
            CefRefPtr<CefV8Context> context = frame->GetV8Context();
            if (found != passwordFills_.end() && context) {
                found->second->ExecuteFunctionWithContext(
                    context, nullptr, {CefV8Value::CreateString(message->GetArgumentList()->GetString(0))});
            }
            return true;
        }
        if (message->GetName() != LOON_IPC_EVALUATE) return false;
        CefRefPtr<CefListValue> args = message->GetArgumentList();
        const int identifier = args->GetInt(0);
        CefRefPtr<ReplyHandler> reply = new ReplyHandler(frame, identifier);
        std::string names, values;
        CefRefPtr<CefV8Context> context = frame->GetV8Context();
        if (!context || !BindArguments(args->GetString(2), names, values)) {
            Fail(reply);
            return true;
        }
        // An async function, as WebKit's callAsyncJavaScript runs one: its arguments are named parameters and a
        // returned promise is awaited. The reply function is passed in, never put where the page can reach it.
        const std::string source = "(function(reply){(async function(" + names + "){\n" + args->GetString(1).ToString() +
                                   "\n})(" + values +
                                   ").then(function(r){reply(true,JSON.stringify(r===undefined?null:r))},"
                                   "function(e){reply(false,JSON.stringify(String(e)))})})";
        if (!context->Enter()) {
            Fail(reply);
            return true;
        }
        CefRefPtr<CefV8Value> run;
        CefRefPtr<CefV8Exception> exception;
        if (context->Eval(source, CefString(), 0, run, exception) && run && run->IsFunction()) {
            CefV8ValueList arguments{CefV8Value::CreateFunction("reply", reply)};
            run->ExecuteFunction(nullptr, arguments);
        } else {
            Fail(reply);
        }
        context->Exit();
        return true;
    }

   private:
    /// Each frame's media script's command function in this process, by Chromium's frame identifier, while its
    /// document lives.
    std::map<std::string, CefRefPtr<CefV8Value>> mediaCommands_;

    /// The function that takes each main frame's passkey answers, by Chromium's frame identifier, while its document
    /// lives.
    std::map<std::string, CefRefPtr<CefV8Value>> passkeyAnswers_;

    /// The function that fills each frame's sign-in fields in this process, by Chromium's frame identifier, while its
    /// document lives.
    std::map<std::string, CefRefPtr<CefV8Value>> passwordFills_;

    void InstallPasswords(CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> context) {
        // Read before the page's scripts, which could put another value in its place. "null" for a sandboxed page.
        CefRefPtr<CefV8Value> origin = context->GetGlobal()->GetValue("origin");
        if (!origin || !origin->IsString()) return;
        CefRefPtr<CefV8Value> fill = Install(context, LOON_PASSWORD_PAGE_SCRIPT,
                                             {CefV8Value::CreateFunction("send", new PasswordHandler(frame, origin->GetStringValue()))});
        if (fill && fill->IsFunction()) passwordFills_[frame->GetIdentifier().ToString()] = fill;
    }

    void InstallPasskeys(CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> context) {
        CefRefPtr<CefV8Value> take = Install(context, LOON_PASSKEY_GESTURE_SCRIPT, {});
        // Read before the page's scripts, which could put another value in its place. "null" for a sandboxed page.
        CefRefPtr<CefV8Value> origin = context->GetGlobal()->GetValue("origin");
        if (!take || !take->IsFunction() || !origin || !origin->IsString()) return;
        CefRefPtr<CefV8Value> answer = Install(
            context, LOON_PASSKEY_PAGE_SCRIPT,
            {CefV8Value::CreateFunction("send", new PasskeyHandler(frame, take, origin->GetStringValue())),
             CefV8Value::CreateBool(true)});
        if (answer && answer->IsFunction()) passkeyAnswers_[frame->GetIdentifier().ToString()] = answer;
    }

    static void Fail(CefRefPtr<ReplyHandler> reply) {
        CefRefPtr<CefV8Value> unused;
        CefString error;
        reply->Execute("reply", nullptr, {CefV8Value::CreateBool(false), CefV8Value::CreateString("null")}, unused,
                       error);
    }

    IMPLEMENT_REFCOUNTING(LoonRendererApp);
};

}  // namespace

int main(int argc, char *argv[]) {
    CefScopedSandboxContext sandbox;
    if (!sandbox.Initialize(argc, argv)) return 1;
    CefScopedLibraryLoader library;
    if (!library.LoadInHelper()) return 1;
    CefMainArgs mainArgs(argc, argv);
    return CefExecuteProcess(mainArgs, new LoonRendererApp(), nullptr);
}
