"""Check release packaging against the pinned vehicle-chat export and manifest."""
import hashlib
import json
from pathlib import Path
import sys
import zipfile


def sha256(stream):
    digest = hashlib.sha256()
    for block in iter(lambda: stream.read(1024 * 1024), b''):
        digest.update(block)
    return digest.hexdigest()


def main():
    root = Path(__file__).resolve().parent.parent
    apk = Path(sys.argv[1]) if len(sys.argv) > 1 else root / 'build/app/outputs/flutter-apk/app-release.apk'
    manifest = json.loads((root / 'assets/ai/model_manifest.json').read_text(encoding='utf-8'))
    export = json.loads((root / 'assets/ai/export_metadata.json').read_text(encoding='utf-8'))
    prefix = 'assets/flutter_assets/'
    with zipfile.ZipFile(apk) as package:
        bundled = json.loads(package.read(prefix + 'assets/ai/model_manifest.json'))
        assert bundled == manifest, 'Packaged manifest differs from source'
        model = prefix + manifest['model_asset']
        ggufs = [name for name in package.namelist() if name.endswith('.gguf')]
        assert ggufs == [model], f'Unexpected bundled models: {ggufs}'
        assert package.getinfo(model).file_size == manifest['bytes'], 'Model size mismatch'
        with package.open(model) as stream:
            assert sha256(stream) == manifest['sha256'], 'Model SHA-256 mismatch'
        for name in ('system_prompt.txt', 'reference_catalog.json', 'model_output.schema.json', 'chat_template.jinja'):
            with package.open(prefix + 'assets/ai/' + name) as stream:
                assert sha256(stream) == export['files'][name], f'Export asset mismatch: {name}'
        native = package.read('lib/arm64-v8a/libcarcare_qwen.so')
        assert b'needs_clarification' in native and b'evidence_ids' in native, 'Old native output grammar is packaged'
        assert not any(name.endswith('.safetensors') for name in package.namelist()), 'Unconverted weights are bundled'
    report = {'apk': str(apk.resolve()), 'bytes': apk.stat().st_size,
              'model_id': manifest['model_id'], 'model_sha256': manifest['sha256'],
              'only_updated_model_bundled': True, 'export_assets_match': True,
              'vehicle_chat_native_grammar': True}
    (root / 'build/model-update/apk-verification.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
