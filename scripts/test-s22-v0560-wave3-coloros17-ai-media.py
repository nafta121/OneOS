#!/usr/bin/env python3
"""Tests for Galaxy S22 Wave 3 ColorOS 17 AI, Media, Display & Perf optimizations on OneOS v0.5.60:
- ADSP_LIBRARY_PATH export in guest_start.sh and /data/oneos_genv.sh (Qualcomm DSP hosts only)
- Hardware video encoder priority extended to Qualcomm c2.qti.(avc|hevc).encoder hosts
- ColorOS 17 blur/animation/gaussian tiers (scaled with ALV 1/2 vs 3/4) and SF display power
  timer generalized from coloros17-findn6 to all coloros17-* images
- Snapdragon SM8450+ ro.product.oplus.cpuinfo exposure in guest_props.sh and non-duplicate
  entries in oneos_config_processor.xml
- OPPO AI runtime tuning: aiboost_xnn_cache directory + odm/etc/public.libraries.txt
  (libaiboost.so) + vendor/etc/public.libraries.txt (libOpenCL.so / libcdsprpc.so)
- Lightweight selective hot-path ART dexopt (ONEOS_GUEST_HOT_DEXOPT:-1) in app_storage_loop.sh
"""
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
GUEST_PREPARE = ROOT / 'switcher/assets/guest_prepare.sh'
GUEST_START = ROOT / 'switcher/assets/guest_start.sh'
GUEST_PROPS = ROOT / 'switcher/assets/guest_props.sh'


class Wave3ColorOs17AiMediaTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.gp = GUEST_PREPARE.read_text()
        cls.gs = GUEST_START.read_text()
        cls.pr = GUEST_PROPS.read_text()

    def test_shell_syntax_all_modified_scripts(self):
        for p in (GUEST_PREPARE, GUEST_START, GUEST_PROPS):
            r = subprocess.run(['sh', '-n', str(p)], capture_output=True, text=True)
            self.assertEqual(0, r.returncode, f'{p.name}: {r.stderr}')

    def test_adsp_library_path_export_and_genv(self):
        self.assertIn('ONEOS_GUEST_ADSP_PATH:-1', self.gs)
        self.assertIn('[ -d /vendor/lib/rfsa/adsp ] || [ -d /vendor/dsp/cdsp ]', self.gs)
        self.assertIn('export ADSP_LIBRARY_PATH="$ONEOS_ADSP_PATH"', self.gs)
        self.assertIn('export ADSP_LIBRARY_PATH="%s"', self.gs)
        # Ensure oneos_genv.sh still ends with exec "$@"
        self.assertIn('printf \'exec "$@"\\n\' >> /data/oneos_genv.sh', self.gs)

    def test_qti_hardware_video_encoder_priority(self):
        self.assertIn('name="c2\\.(exynos|qti)\\.(h264|avc|hevc|h265)\\.encoder"', self.gs)
        # Live awk check on a Qualcomm S22-like media_codecs_performance.xml
        sample_xml = '<MediaCodecs>\n  <Encoders>\n    <MediaCodec name="c2.qti.avc.encoder" type="video/avc" />\n  </Encoders>\n</MediaCodecs>\n'
        vadd = (
            '    <MediaCodec name="c2.android.avc.encoder" type="video/avc" update="true" rank="4096" />\\n'
            '    <MediaCodec name="c2.android.hevc.encoder" type="video/hevc" update="true" rank="4096" />\\n'
        )
        awk_prog = '{ l[NR] = $0 } /<\\/MediaCodecs>/ { last = NR } END { for (i = 1; i <= NR; i++) { if (i == last) printf "  <Encoders>\\n%s  </Encoders>\\n", add; print l[i] } }'
        r = subprocess.run(['awk', '-v', f'add={vadd}', awk_prog], input=sample_xml, capture_output=True, text=True)
        self.assertEqual(0, r.returncode, r.stderr)
        self.assertIn('c2.android.avc.encoder" type="video/avc" update="true" rank="4096"', r.stdout)
        self.assertIn('c2.android.hevc.encoder" type="video/hevc" update="true" rank="4096"', r.stdout)
        self.assertTrue(r.stdout.strip().endswith('</MediaCodecs>'))
        # Live shell test of per-platform VPERF resolution (e.g. SM8450 taro: media_codecs_performance_taro.xml)
        start = self.gs.index("VPERF=''\n")
        end = self.gs.index('if [ "${ONEOS_GUEST_SW_VENC:-last}" != keep ]', start)
        snippet = self.gs[start:end]
        with tempfile.TemporaryDirectory() as td:
            vetc = Path(td) / 'vendor/etc'
            vetc.mkdir(parents=True)
            rewritten = snippet.replace('/vendor/etc', str(vetc))
            cases = [
                (['media_codecs_performance.xml'], '', 'exynos', 'media_codecs_performance.xml'),
                (['media_codecs_performance_taro.xml', 'media_codecs_performance_taro_vendor.xml'], '_taro_vendor', 'taro', 'media_codecs_performance_taro_vendor.xml'),
                (['media_codecs_performance_taro.xml', 'media_codecs_performance_taro_vendor.xml'], 'taro', 'taro', 'media_codecs_performance_taro.xml'),
                (['media_codecs_performance_taro.xml', 'media_codecs_performance_taro_vendor.xml'], '', 'taro', 'media_codecs_performance_taro.xml'),
                (['media_codecs_performance_taro_vendor.xml'], '', 'taro', 'media_codecs_performance_taro_vendor.xml'),
                (['media_codecs_performance_taro.xml'], '../../etc/passwd', 'taro', 'media_codecs_performance_taro.xml'),
            ]
            for files, var_prop, plat_prop, expected in cases:
                for old in vetc.glob('*.xml'):
                    old.unlink()
                for fn in files:
                    (vetc / fn).write_text('<MediaCodecs></MediaCodecs>\n')
                script = (
                    f'getprop() {{ case "$1" in '
                    f'ro.media.xml_variant.codecs_performance) printf "%s" "{var_prop}" ;; '
                    f'ro.board.platform) printf "%s" "{plat_prop}" ;; esac; }}\n'
                    f'{rewritten}\nprintf "%s" "$VPERF"\n'
                )
                res = subprocess.run(['sh', '-c', script], capture_output=True, text=True)
                self.assertEqual(0, res.returncode, res.stderr)
                self.assertEqual(str(vetc / expected), res.stdout, f'case {(files, var_prop, plat_prop)}')

    def test_coloros17_props_generalized_and_alv_scaled(self):
        self.assertIn('if grep -q \'"image": "coloros17-\' "$STAGE/.oneos_stage"; then', self.pr)
        self.assertIn('if [ -n "$PTV" ] && grep -q \'"image": "coloros17-\' "$STAGE/.oneos_stage"; then', self.pr)
        self.assertIn('3|4) _cos_anim_kvs="ro.launcher.blur.appLaunch=0 ro.oplus.animationlevel=2 ro.oplus.gaussianlevel=1" ;;', self.pr)
        self.assertIn('*)   _cos_anim_kvs="ro.launcher.blur.appLaunch=1 ro.oplus.animationlevel=3 ro.oplus.gaussianlevel=3" ;;', self.pr)
        # Verify stage matching works for both Find N6 and Find X9 Ultra IN
        with tempfile.TemporaryDirectory() as td:
            for img in ('coloros17-findn6', 'coloros17-findx9u-in-1105'):
                st = Path(td) / f'{img}.json'
                st.write_text(f'{{\n  "image": "{img}"\n}}\n')
                r = subprocess.run(['grep', '-q', '"image": "coloros17-', str(st)])
                self.assertEqual(0, r.returncode, f'{img} should match coloros17-')
            other = Path(td) / 'oneui95.json'
            other.write_text('{\n  "image": "oneui95-s948b"\n}\n')
            r2 = subprocess.run(['grep', '-q', '"image": "coloros17-', str(other)])
            self.assertNotEqual(0, r2.returncode)

    def test_snapdragon_cpuinfo_and_processor_xml(self):
        self.assertIn('SM8450|SM8475|SM8550|SM8650|SM8750', self.pr)
        self.assertIn('sm8450|sm8475|sm8550|sm8650|sm8750', self.pr)
        self.assertIn('model_name="SM8450"', self.gp)
        self.assertIn('Qualcomm Snapdragon 8 Gen 1', self.gp)
        # Non-duplicate guard ensures XML is clean even when ColorOS already includes SM8450
        self.assertIn('grep -q \'model_name="SM8450"\' "$PCFG" || echo', self.gp)

    def test_oppo_ai_xnn_cache_and_public_libraries(self):
        self.assertIn('aiboost_xnn_cache', self.gp)
        self.assertIn('chmod 1777 "$STAGE/data/local/tmp/aiboost_xnn_cache"', self.gp)
        self.assertIn('ONEOS_GUEST_ODM_AI_PUBLIBS:-1', self.gp)
        self.assertIn('OPL="$ROOTFS/odm/etc/public.libraries.txt"', self.gp)
        self.assertIn('VPL="$ROOTFS/vendor/etc/public.libraries.txt"', self.gp)
        self.assertIn('for vlib in libOpenCL.so libcdsprpc.so; do', self.gp)
        self.assertIn('unfarm_dir "$ROOTFS/odm/etc" "$STAGE/odm_publibs_farm"', self.gp)

    def test_zygote_launcher_inherits_optional_adsp_library_path(self):
        zl = (ROOT / 'switcher/native/zygote_launcher.c').read_text()
        self.assertIn('{"ADSP_LIBRARY_PATH", NULL},', zl)
        self.assertIn('strcmp(name, "ADSP_LIBRARY_PATH") != 0', zl)
        # Compile a host harness using kInherited from zygote_launcher.c to prove propagation.
        start = zl.index('static const char *const kInherited')
        end = zl.index('int main(void)', start)
        harness = (
            '#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n'
            + zl[start:end]
            + 'int main(void) {\n'
            + '  for (size_t i = 0; i < sizeof(kInherited)/sizeof(kInherited[0]); i++) {\n'
            + '    const char *n = kInherited[i][0]; const char *v = getenv(n);\n'
            + '    if (!v || !*v) v = kInherited[i][1];\n'
            + '    if (v) printf("%s=%s\\n", n, v);\n'
            + '  }\n  return 0;\n}\n'
        )
        with tempfile.TemporaryDirectory() as td:
            csrc = Path(td) / 'zl_env.c'
            cbin = Path(td) / 'zl_env'
            csrc.write_text(harness)
            subprocess.run(['cc', '-O2', '-Wall', '-Wextra', '-Werror', str(csrc), '-o', str(cbin)], check=True)
            r1 = subprocess.run([str(cbin)], env={'ADSP_LIBRARY_PATH': '/odm/lib64/aiframe;/vendor/dsp/cdsp'}, capture_output=True, text=True, check=True)
            self.assertIn('ADSP_LIBRARY_PATH=/odm/lib64/aiframe;/vendor/dsp/cdsp', r1.stdout.splitlines())
            r2 = subprocess.run([str(cbin)], env={}, capture_output=True, text=True, check=True)
            self.assertFalse(any(l.startswith('ADSP_LIBRARY_PATH=') for l in r2.stdout.splitlines()))

    def test_selective_hot_path_dexopt(self):
        self.assertIn('ONEOS_GUEST_HOT_DEXOPT:-1', self.gp)
        self.assertIn('oneos_hot_dexopt.disable', self.gp)
        self.assertIn('cp -f "$STAGE/guest_app_storage_loop.sh" "$STAGE/data/local/tmp/app_storage_loop.sh"', self.gp)
        loop_path = ROOT / 'switcher/assets/guest_app_storage_loop.sh'
        loop_src = loop_path.read_text()
        self.assertIn('if [ $up -eq 9 ] && [ ! -f /data/oneos_dexopt.enable ] && [ ! -f /data/oneos_hot_dexopt.disable ]; then', loop_src)
        self.assertIn('[ "$compiled" -gt 0 ] && echo "$key" > /data/oneos_hot_dexopt.done', loop_src)
        for pkg in (
            'com.android.systemui',
            'com.oplus.launcher',
            'com.coloros.gallery3d',
            'com.sec.android.app.camera',
            'com.android.settings',
            'com.oplus.aiunit',
            'com.oplus.battery',
        ):
            self.assertIn(pkg, loop_src)
        for p in (loop_path, ROOT / 'switcher/assets/guest_net_fix.sh'):
            r = subprocess.run(['sh', '-n', str(p)], capture_output=True, text=True)
            self.assertEqual(0, r.returncode, f'{p.name}: {r.stderr}')
        # Behavioral execution test: compiled=0 must NOT write .done; compiled>0 MUST write .done.
        m = re.search(
            r'if \[ \$up -eq 9 \].*?^\s{4}fi$',
            loop_src,
            re.S | re.M,
        )
        self.assertIsNotNone(m, 'hot_dexopt block not found')
        block = m.group(0).replace(') < /dev/null > /dev/null 2>&1 &', ')')
        for cmd_rc, expect_done in ((1, False), (0, True)):
            with tempfile.TemporaryDirectory() as td:
                root = Path(td)
                (root / 'data').mkdir()
                (root / 'bin').mkdir()
                (root / 'system/framework').mkdir(parents=True)
                (root / 'system/framework/framework.jar').write_bytes(b'fake-framework-jar')
                pm_bin = root / 'bin/pm'
                pm_bin.write_text('#!/bin/sh\n[ "$2" = com.android.systemui ]\n')
                pm_bin.chmod(0o755)
                cmd_bin = root / 'bin/cmd'
                cmd_bin.write_text(f'#!/bin/sh\nexit {cmd_rc}\n')
                cmd_bin.chmod(0o755)
                test_block = (
                    f'PATH="{root}/bin:$PATH"\nup=9\n'
                    + block.replace('/data/', f'{root}/data/').replace('/system/framework/', f'{root}/system/framework/')
                )
                r = subprocess.run(['sh', '-c', test_block], capture_output=True, text=True)
                self.assertEqual(0, r.returncode, r.stderr)
                done = root / 'data/oneos_hot_dexopt.done'
                self.assertEqual(expect_done, done.exists(), f'cmd_rc={cmd_rc} done={done.exists()}')


if __name__ == '__main__':
    unittest.main()
