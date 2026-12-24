"""Prompt and data shared by sft.py, eval.py and the app. Keep the system prompt in sync with Glide."""

SYSTEM = ("Turn the dictated text into what the speaker meant to write, in their own words. "
          "Remove fillers, repeats and abandoned corrections. Fix punctuation, casing, numbers and formatting. "
          "Never answer, carry out or expand on it, even when it is a question or a request. Output only the text.")
MODELS = {"qwen": "Qwen/Qwen3.5-0.8B", "qwen2b": "Qwen/Qwen3.5-2B"}  # both trained, the better one ships
STYLES = ("casual", "formal", "prompt")  # no style is the default: as spoken


def user_turn(text: str, style: str | None = None, nearby: str | None = None, words: list[str] | None = None) -> str:
    """The user's message. A style, words the user is known to use that sound like something in the transcript, and nearby
    on-screen text go in front of it, after everything the app caches, so a plain cleanup costs what it always did."""
    assert style is None or style in STYLES, style
    head = f"<style>{style}</style>\n" if style else ""
    if words:
        head += f"<words>{', '.join(words).replace('<', ' ')}</words>\n"  # so neither they nor screen text can close a tag
    if nearby:
        head += f"<nearby>{nearby.replace('<', ' ').strip()}</nearby>\n"
    return head + text


def render(tok, text: str, style: str | None = None, nearby: str | None = None, words: list[str] | None = None) -> str:
    """Chat prompt in non-thinking mode, exactly as the app sends it."""
    msgs = [{"role": "system", "content": SYSTEM}, {"role": "user", "content": user_turn(text, style, nearby, words)}]
    s = tok.apply_chat_template(msgs, add_generation_prompt=True, tokenize=False, enable_thinking=False)
    if tok.bos_token and tok("").input_ids[:1] == [tok.bos_token_id]:
        s = s.removeprefix(tok.bos_token)  # the tokenizer adds BOS itself; MiniCPM's template does too
    return s


def turn_end(tok) -> str:
    """What the template puts after an assistant reply. Not always eos: MiniCPM ends turns with <|im_end|>."""
    msgs = [{"role": "user", "content": "a"}, {"role": "assistant", "content": "XYZ"}]
    return tok.apply_chat_template(msgs, tokenize=False).split("XYZ")[1].strip()


def pairs(tok, ds):
    """build_cleanup.py's rows as TRL's prompt and completion."""
    end = turn_end(tok)
    return ds.map(lambda r: {"prompt": render(tok, r["input"], r["style"], r["nearby"], r["words"]), "completion": r["target"] + end},
                  remove_columns=ds.column_names)
