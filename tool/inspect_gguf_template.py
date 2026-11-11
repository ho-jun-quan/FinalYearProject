"""Read GGUF metadata without loading tensors; stdlib only."""
import json
import struct
import sys


def metadata(path):
    with open(path, 'rb') as stream:
        def number(fmt):
            return struct.unpack('<' + fmt, stream.read(struct.calcsize(fmt)))[0]

        def string():
            return stream.read(number('Q')).decode('utf-8')

        def value(kind):
            if kind == 8:
                return string()
            if kind == 9:
                item_kind, count = number('I'), number('Q')
                return [value(item_kind) for _ in range(count)]
            return number({0: 'B', 1: 'b', 2: 'H', 3: 'h', 4: 'I', 5: 'i',
                           6: 'f', 7: '?', 10: 'Q', 11: 'q', 12: 'd'}[kind])

        assert stream.read(4) == b'GGUF'
        assert number('I') == 3
        number('Q')
        entries = number('Q')
        result = {}
        for _ in range(entries):
            key = string()
            data = value(number('I'))
            if key in ('general.architecture', 'general.name', 'tokenizer.chat_template'):
                result[key] = data
        return result


if __name__ == '__main__':
    print(json.dumps(metadata(sys.argv[1]), ensure_ascii=True, indent=2))
