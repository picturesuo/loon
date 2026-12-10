// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Loon Helper: the program every Chromium child process (renderer, GPU, network and the rest) runs. It sits
// in `Loon Helper.app` and its variants beside `Chromium Embedded Framework.framework`, where CEF's loaders look.
// In a renderer it also answers Loon's script calls and reports a document's first text input.

#include <string>

#include "include/cef_app.h"
#include "include/cef_parser.h"
#include "include/cef_sandbox_mac.h"
#include "include/cef_v8.h"
#include "include/wrapper/cef_library_loader.h"

#include "LoonChromiumIPC.h"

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

/// Tells the browser process that a document received text input.
class TextInputHandler : public CefV8Handler {
   public:
    explicit TextInputHandler(CefRefPtr<CefFrame> frame) : frame_(frame) {}

    bool Execute(const CefString &, CefRefPtr<CefV8Value>, const CefV8ValueList &, CefRefPtr<CefV8Value> &,
                 CefString &) override {
        frame_->SendProcessMessage(PID_BROWSER, CefProcessMessage::Create(LOON_IPC_TEXT_INPUT));
        return true;
    }

   private:
    CefRefPtr<CefFrame> frame_;
    IMPLEMENT_REFCOUNTING(TextInputHandler);
};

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

class LoonRendererApp : public CefApp, public CefRenderProcessHandler {
   public:
    CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override { return this; }

    void OnContextCreated(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                          CefRefPtr<CefV8Context> context) override {
        // The first text typed in a document; Loon keeps a page with typed text awake, as it does on WebKit.
        CefRefPtr<CefV8Value> install;
        CefRefPtr<CefV8Exception> exception;
        const char *script =
            "(function(notify){addEventListener('input',function(){notify()},{capture:true,once:true})})";
        if (!context->Eval(script, CefString(), 0, install, exception) || !install || !install->IsFunction()) return;
        CefV8ValueList arguments{CefV8Value::CreateFunction("notify", new TextInputHandler(frame))};
        install->ExecuteFunction(nullptr, arguments);
    }

    bool OnProcessMessageReceived(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefProcessId,
                                  CefRefPtr<CefProcessMessage> message) override {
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
