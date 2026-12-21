"""Fine-tunes the cleanup model on build_cleanup.py's pairs, with an extra penalty for repeating what cleanup removes.

    python training/cleanup/sft.py --model qwen --data cleanup2/data --out qwen-sft      # one rented GPU; then --model qwen2b
    python training/cleanup/sft.py --data cleanup2/data --max_steps 3 --bs 2             # smoke test, Mac
    python training/cleanup/sft.py --selftest

The penalty follows "Mind the Pause" (arXiv 2605.12242): cross-entropy plus LAMBDA times the mean of -log(1 - p), where p is what the
model gives, at each position of the answer, to the tokens of the user's message that the right answer does not use. Those are
the fillers, the words taken back and any nearby text, so no extra labels are needed.
"""

import argparse
from pathlib import Path

import torch

LAMBDA = 1.0


def penalized_loss(logits, labels, prompts, weight=LAMBDA):
    """logits [N, V] at the N answer positions of a batch and their labels; prompts: for each answer position's row,
    (tokens of its message, tokens of its answer, how many positions it has)."""
    logp = torch.log_softmax(logits.float(), -1)
    ce = -logp.gather(-1, labels[:, None]).squeeze(-1)
    copied, at = [], 0
    for said, meant, n in prompts:
        unwanted = said.unique()
        unwanted = unwanted[~torch.isin(unwanted, meant)]
        copied.append(logp[at:at + n].index_select(-1, unwanted).exp().sum(-1))
        at += n
    penalty = -torch.log1p(-torch.cat(copied).clamp(max=1 - 1e-6))
    return (ce + weight * penalty).mean()


def selftest():
    # The message is tokens 1 2 3, the answer 1 3: copying 2 is what the penalty is for.
    labels, prompts = torch.tensor([1, 3]), [(torch.tensor([1, 2, 3]), torch.tensor([1, 3]), 2)]
    right = torch.tensor([[0, 5.0, 0, 0, 0], [0, 0, 0, 5.0, 0]])
    copies, invents = right.clone(), right.clone()
    copies[1, 2] = 5.0   # as sure of the filler as of the right word
    invents[1, 4] = 5.0  # as sure of a word nobody said
    plain = [penalized_loss(x, labels, prompts, 0).item() for x in (right, copies, invents)]
    full = [penalized_loss(x, labels, prompts).item() for x in (right, copies, invents)]
    assert abs(plain[1] - plain[2]) < 1e-6 and full[1] > full[2] + 0.2, (plain, full)
    assert abs(full[0] - plain[0]) < 0.02  # a good answer is hardly penalized
    print("sft ok")


def main(a):
    from datasets import load_dataset
    from huggingface_hub import snapshot_download
    from transformers import AutoTokenizer
    from trl import SFTConfig, SFTTrainer

    from common import MODELS, pairs, turn_end

    model = MODELS.get(a.model, a.model)
    tok = AutoTokenizer.from_pretrained(model)
    cuda = torch.cuda.is_available()
    data = load_dataset("parquet", data_files={s: str(a.data / f"{s}.parquet") for s in ("train", "test")})
    train, test = (pairs(tok, data[s]) for s in ("train", "test"))
    shared = len(tok(train[0]["prompt"].split("<|im_start|>user\n")[0]).input_ids)  # the system prompt isn't something to copy

    class Trainer(SFTTrainer):
        def compute_loss(self, model, inputs, return_outputs=False, num_items_in_batch=None):
            ids, labels = inputs["input_ids"], inputs["labels"][:, 1:]
            with self.accelerator.autocast():  # accelerate only wraps model.forward, which this skips
                hidden = model.model(input_ids=ids, attention_mask=inputs["attention_mask"]).last_hidden_state[:, :-1]
            answer = labels != -100
            rows = []
            for row, mask in zip(ids, answer):
                start = int(mask.nonzero()[0]) + 1  # labels are shifted by one
                rows.append((row[shared:start], row[1:][mask], int(mask.sum())))
            # The head only where there is an answer: 248k logits a token are most of the memory.
            loss = penalized_loss(model.lm_head(hidden[answer].to(model.lm_head.weight.dtype)), labels[answer], rows)
            return (loss, {"loss": loss}) if return_outputs else loss

    cfg = SFTConfig(
        output_dir=a.out, max_steps=a.max_steps, num_train_epochs=a.epochs, per_device_train_batch_size=a.bs,
        per_device_eval_batch_size=a.bs, learning_rate=a.lr, lr_scheduler_type="cosine", warmup_steps=200, weight_decay=0.0,
        bf16=cuda, max_length=1024, completion_only_loss=True, eos_token=turn_end(tok), train_sampling_strategy="group_by_length",
        prediction_loss_only=True,
        logging_steps=20, save_strategy="steps", save_steps=1000, save_total_limit=1, report_to="none")
    trainer = Trainer(model=model, args=cfg, train_dataset=train, eval_dataset=test, processing_class=tok)
    trainer.train(resume_from_checkpoint=any(Path(a.out).glob("checkpoint-*")) or None)
    trainer.save_model(a.out)
    print(trainer.evaluate())
    # vLLM loads Qwen3.5 as multimodal and refuses a checkpoint without its image-processor config
    if model in MODELS.values():
        snapshot_download(model, allow_patterns=["*preprocessor_config.json"], local_dir=a.out)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--model", default="qwen", help="qwen, qwen2b or a checkpoint folder")
    p.add_argument("--data", type=Path)
    p.add_argument("--out", default="cleanup-sft")
    p.add_argument("--max_steps", type=int, default=-1)
    p.add_argument("--epochs", type=float, default=1)
    p.add_argument("--bs", type=int, default=64)
    p.add_argument("--lr", type=float, default=2e-5)
    p.add_argument("--selftest", action="store_true")
    a = p.parse_args()
    selftest() if a.selftest else main(a)
