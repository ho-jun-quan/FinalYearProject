"""Smoke-test the bundled export against a localhost llama.cpp server.

Uses the *Android JNI grammar* and exact ChatML prompt, not a different server
chat template. No dependency installation or remote service is required.
"""
import argparse
import json
from pathlib import Path
import re
import urllib.request


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--server', default='http://127.0.0.1:18763')
    parser.add_argument('--output', default='build/model-update/inference-smoke.json')
    args = parser.parse_args()
    if not args.server.startswith('http://127.0.0.1:'):
        parser.error('Use a localhost-only inference server')
    root = Path(__file__).resolve().parent.parent
    system = (root / 'assets/ai/system_prompt.txt').read_text(encoding='utf-8').strip()
    catalog = json.loads((root / 'assets/ai/reference_catalog.json').read_text(encoding='utf-8'))
    entries = {entry['id']: entry for entry in catalog['entries']}
    source = (root / 'android/app/src/main/cpp/carcare_qwen.cpp').read_text(encoding='utf-8')
    grammar = re.search(r'R"gbnf\((.*?)\)gbnf"', source, re.S)[1]

    def reply(answer, intent, focus=None, evidence=()):
        return dict(answer=answer, intent=intent, focus=focus,
                    evidence_ids=list(evidence), needs_clarification=False)

    def reference(identity):
        return {key: value for key, value in entries[identity].items()
                if key in ('id', 'title', 'description', 'possible_causes', 'possible_symptoms', 'unit')}

    dtc = reference('dtc:B0006')
    pid = reference('pid:01:07')
    definition = reply(f"The supplied reference defines B0006 as: {dtc['title']}. "
                       'This reference entry does not prove a current vehicle fault or provide a live measurement.',
                       'definition', dtc['id'], [dtc['id']])
    probes = [
        ('dtc-definition', {'references': [dtc]}, 'Explain B0006.', definition, []),
        ('dtc-follow-up', {'references': [dtc]}, 'What causes it?',
         reply('The supplied reference lists possible factors: ' + '; '.join(dtc['possible_causes']) +
               '. These are possibilities, not a confirmed failed part. A qualified mechanic must confirm the cause.',
               'causes', dtc['id'], [dtc['id']]), [('Explain B0006.', definition)]),
        ('pid-definition', {'references': [pid]}, 'Explain mode 01 PID 07.',
         reply(f"The supplied reference defines pid 01 07 as: {pid['title']}. "
               'This reference entry does not prove a current vehicle fault or provide a live measurement.',
               'definition', pid['id'], [pid['id']]), []),
        ('recorded-zero-rpm', {'readings': {'rpm': {'value': 0, 'unit': 'rpm', 'state': 'recorded', 'recorded_at': None}}},
         'Explain my recorded RPM.', reply('Recorded rpm: 0 rpm. Recorded at: timestamp unavailable. '
         'These records cannot establish current vehicle health.', 'reading', 'rpm'), []),
        ('stale-rpm', {'readings': {'rpm': {'value': 820, 'unit': 'rpm', 'state': 'stale', 'recorded_at': '2026-11-03T12:00:00.000Z'}}},
         'Explain my recorded RPM.', reply('RPM is stale; no current measurement can be inferred. '
         'These records cannot establish current vehicle health.', 'reading', 'rpm'), []),
    ]
    results = []
    for name, context, question, expected, history in probes:
        prompt = f'<|im_start|>system\n{system}<|im_end|>\n'
        first_question = history[0][0] if history else question
        first = json.dumps({'contract': 'vehicle-chat-v1', 'context': context, 'question': first_question},
                           ensure_ascii=False, separators=(',', ':'))
        prompt += f'<|im_start|>user\n{first}<|im_end|>\n'
        for _, previous in history:
            prompt += '<|im_start|>assistant\n' + json.dumps(previous, ensure_ascii=False, separators=(',', ':')) + '<|im_end|>\n'
            prompt += f'<|im_start|>user\n{question}<|im_end|>\n'
        prompt += '<|im_start|>assistant\n'
        request = urllib.request.Request(args.server + '/completion', data=json.dumps({
            'prompt': prompt, 'n_predict': 512, 'temperature': 0, 'grammar': grammar,
            'cache_prompt': False, 'stream': False,
        }).encode(), headers={'Content-Type': 'application/json'})
        with urllib.request.urlopen(request, timeout=120) as response:
            generated = json.load(response)
        actual = json.loads(generated['content'])
        passed = actual == expected and not generated.get('stopped_limit', False)
        results.append({'probe': name, 'passed': passed, 'expected': expected, 'actual': actual,
                        'prompt_tokens': generated.get('tokens_evaluated'),
                        'generated_tokens': generated.get('tokens_predicted')})
        print(f'{name}: {"PASS" if passed else "FAIL"}', flush=True)
    output = root / args.output
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(results, indent=2, ensure_ascii=False) + '\n', encoding='utf-8')
    if not all(result['passed'] for result in results):
        raise SystemExit('Model smoke test failed; inspect ' + str(output))


if __name__ == '__main__':
    main()
