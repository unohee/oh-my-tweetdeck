// Created: 2027-01-01
// Purpose: The output formats that vLLM, Ollama and Open WebUI know how to take apart, whole and with markers missing: only the post may reach the composer.
// Dependencies: OhMyTweetDeckCore through run_app_probe.sh; a scripted transport, no network, no keychain. Formats copied on 2027-01-01 from vllm-project/vllm (vllm/reasoning, vllm/parser, vllm/renderers), ollama/ollama (model/parsers) and open-webui (utils/middleware.py)
// Test Status: manual, about 2 s after the build
// Usage: testing/run_app_probe.sh testing/reasoning_formats_probe_270101_v1.swift
import Foundation
import OhMyTweetDeckCore

setvbuf(stdout, nil, _IONBF, 0)
let bundleID = "dev.unohee.OhMyTweetDeck.probe"
@MainActor final class CookieVault {
    func restore() async {}
    func saveNow() async {}
}

struct Scripted: HTTPTransport {
    let content: String
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

/// `open` reasoning `close` `answer` post `end`; an empty part is one the format does not have.
struct Format { let name, open, close, answer, end: String }
func tags(_ name: String, _ open: String, _ close: String) -> Format { Format(name: name, open: open, close: close, answer: "\n\n", end: "") }
let formats = [
    tags("DeepSeek, Qwen, GLM, Step, OLMo, Nemotron, Ripple", "<think>\n", "\n</think>"), tags("Open WebUI thinking", "<thinking>", "</thinking>"),
    tags("Open WebUI reason", "<reason>", "</reason>"), tags("Open WebUI reasoning", "<reasoning>", "</reasoning>"), tags("Open WebUI thought", "<thought>", "</thought>"),
    tags("Open WebUI Thought", "<Thought>", "</Thought>"), tags("Open WebUI attributes", "<think type=\"deep\">", "</think>"), tags("Open WebUI triangles", "◁think▷", "◁/think▷"),
    tags("Seed OSS", "<seed:think>", "</seed:think>"), tags("MiniMax M3", "<mm:think>", "</mm:think>"), tags("Hunyuan v4", "<think:x1>", "</think:x1>"),
    tags("K2 high", "<ifm|think>", "</ifm|think>"), tags("K2 medium", "<ifm|think_fast>", "</ifm|think_fast>"), tags("K2 low", "<ifm|think_faster>", "</ifm|think_faster>"),
    tags("Mistral", "[THINK]", "[/THINK]"), tags("PLaMo 3", "<|plamo:begin_think:plamo|>", "<|plamo:end_think:plamo|>"),
    Format(name: "Gemma 4", open: "<|channel>thought\n", close: "<channel|>", answer: "", end: "<turn|>"),
    Format(name: "Cohere Command A", open: "<|START_THINKING|>", close: "<|END_THINKING|>", answer: "<|START_RESPONSE|>", end: "<|END_RESPONSE|><|END_OF_TURN_TOKEN|>"),
    Format(name: "Cohere Command A+", open: "<|START_THINKING|>", close: "<|END_THINKING|>", answer: "<|START_TEXT|>", end: "<|END_TEXT|>"),
    Format(name: "ERNIE 4.5", open: "<think>\n", close: "\n</think>\n\n", answer: "<response>\n", end: "\n</response>\n"),
    Format(name: "Hunyuan A13B", open: "<think>\n", close: "\n</think>\n", answer: "<answer>\n", end: "\n</answer>"),
    Format(name: "Open WebUI solution", open: "<|begin_of_thought|>", close: "<|end_of_thought|>", answer: "<|begin_of_solution|>", end: "<|end_of_solution|>"),
    Format(name: "gpt-oss", open: "<|channel|>analysis<|message|>", close: "<|end|>", answer: "<|start|>assistant<|channel|>final<|message|>", end: "<|return|>"),
    Format(name: "Kimi K3", open: "<|open|>think<|sep|>", close: "<|close|>think<|sep|>", answer: "<|open|>response<|sep|>", end: "<|close|>response<|sep|><|close|>message<|sep|>"),
    Format(name: "Kimi K3 spaced", open: "<|open|> think <|sep|>", close: "<|close|> think <|sep|>", answer: "<|open|> response <|sep|>", end: "<|close|> response <|sep|>"),
    Format(name: "Muse", open: " to=self<|message|>", close: "<|eom|>", answer: "<|start|>assistant to=user<|message|>", end: "<|eot|>"),
    Format(name: "Muse without recipient", open: " to=self<|message|>", close: "<|eom|>", answer: "<|start|>assistant<|message|>", end: "<|eot|>"),
    Format(name: "Inkling", open: "<|content_thinking|>", close: "<|end_message|>", answer: "<|message_model|><|content_text|>", end: "<|end_message|><|content_model_end_sampling|>"),
    Format(name: "INTELLECT-4", open: "", close: "", answer: "<｜user｜><｜content｜>", end: "</｜content｜></｜user｜><｜return｜>"),
    Format(name: "INTELLECT-4 named", open: "", close: "", answer: "<｜user｜><｜name｜>Kim</｜name｜><｜content｜>", end: "</｜content｜></｜user｜>"),
    Format(name: "Granite", open: "Here is my thought process: ", close: " ", answer: "Here is my response: ", end: ""),
    Format(name: "Granite quantised", open: "Here's my thought process:\n", close: "\n", answer: "Here's my response:\n", end: ""),
]

var right = 0, total = 0
@MainActor func expect(_ name: String, draft: String, answer: String, _ wanted: String?) async {
    let provider = AIProvider(kind: .custom, baseURL: URL(string: "https://model.invalid/v1")!, apiKey: nil, model: "m")
    let got = try? await DraftAssistant(provider: provider, transport: Scripted(content: answer)).rewrite(draft, .polish, limit: nil)
    total += 1
    if got == wanted { right += 1 } else { print("  \(name): \(answer.debugDescription) gives \(got?.debugDescription ?? "an error"), should be \(wanted?.debugDescription ?? "an error")") }
}

let thought = "The user wants a polish. Option 1: \"Short one\"\n\nOption 2: \"Longer one\""
let posts = ["Shipping today.", "오늘 출시했다 🎉\n\nhttps://example.com/a?b=c&d=1 @someone #swift", "\"Dune\" and \"Emma\" are out", "My answer to the response: I <3 a < b > c"]
for f in formats {
    for post in posts {
        let wrapped = f.answer + post + f.end
        await expect("\(f.name), whole", draft: post, answer: f.open + thought + f.close + wrapped, post)
        await expect("\(f.name), end of the answer missing", draft: post, answer: f.open + thought + f.close + f.answer + post, post)
        await expect("\(f.name), opening marker missing", draft: post, answer: thought + f.close + wrapped, post)
        await expect("\(f.name), no reasoning", draft: post, answer: wrapped, post)
        await expect("\(f.name), quoted", draft: post, answer: f.open + thought + f.close + f.answer + "“" + post + "”" + f.end, post)
        if f.answer != "\n\n", f.answer != "" {
            await expect("\(f.name), closing marker missing", draft: post, answer: f.open + thought + "\n" + wrapped, post)
        }
        if f.open != "" {
            let naming = "I saw \(f.open.trimmingCharacters(in: .whitespacesAndNewlines)) today"
            await expect("\(f.name), cut off in the reasoning", draft: post, answer: f.open + thought, nil)
            await expect("\(f.name), a draft that names the marker", draft: naming, answer: f.open + thought + f.close + f.answer + naming + f.end, naming)
        }
    }
}
for (draft, answer) in [
    ("my response: no", "Here is my response: no"), ("My thought process: ship early", "Here's my thought process: ship early."), ("a thought\nfor today", "A thought\nfor today"),
    ("Wrap it in <answer> tags", "Wrap it in <answer> tags."), ("<response>200</response> is all I get", "<response>200</response> is all I get!"), ("I think to=user is odd", "I think to=user is odd."),
    ("Thought\nof the day", "Thought\nof the day!"), ("Here's my response: no", "Here is my response: no"),
] {
    await expect("the post's own words", draft: draft, answer: answer, answer)
    await expect("the post's own words after reasoning", draft: draft, answer: "<think>\(thought)</think>\n\(answer)", answer)
}
await expect("Gemma 4, label without its marker", draft: "hi", answer: "thought\nHi there", "Hi there")
print("output formats: \(right)/\(total) right")
exit(right == total ? 0 : 1)
