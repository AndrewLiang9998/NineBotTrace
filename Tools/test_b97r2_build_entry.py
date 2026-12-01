"""Exercise shell orchestration using a fake Xcode CLI; NOT an Apple SDK build."""
import os, pathlib, shutil, subprocess, tempfile, unittest, zipfile
ROOT=pathlib.Path(__file__).resolve().parents[1]

@unittest.skipUnless(os.name == "posix" and shutil.which("bash"), "POSIX bash orchestration only")
class BuildEntryTests(unittest.TestCase):
    def simulate(self, mode, *, swift='6.2.1', xcode='26.2', sdk='26.2', fail=''):
        with tempfile.TemporaryDirectory(prefix='trace-mock-build-') as td:
            root=pathlib.Path(td); tools=root/'Tools'; tools.mkdir(); bin=root/'bin'; bin.mkdir()
            shutil.copy(ROOT/'Native-Compile-Check.command',root)
            shutil.copy(ROOT/'Tools/check_apple_toolchain.sh',tools)
            project=root/'NineBotTrace.xcodeproj'; project.mkdir(); (project/'project.pbxproj').touch()
            def stub(name, body):
                p=bin/name;p.write_text('#!/bin/bash\n'+body+'\n');p.chmod(0o755)
            stub('uname','case "$1" in -s) echo Darwin;; -m) echo arm64;; *) exit 2;; esac')
            stub('sw_vers','echo MockMac')
            stub('xcrun','case "$*" in "swiftc --version") echo "Apple Swift version $MOCK_SWIFT";; "--sdk iphoneos --show-sdk-version") echo "$MOCK_SDK";; *) exit 2;; esac')
            stub('xcodebuild', '''case "$1" in
-version) printf 'Xcode %s\\nBuild version MOCK\\n' "$MOCK_XCODE"; exit 0;;
-showsdks) echo 'mock SDK list'; exit 0;;
esac
cfg=''; sdk=''; bundle=''
while [ "$#" -gt 0 ]; do
 case "$1" in -configuration) cfg=$2; shift;; -sdk) sdk=$2; shift;; -resultBundlePath) bundle=$2; shift;; esac
 shift
done
printf '%s-%s\\n' "$sdk" "$cfg" >> "$MOCK_CALLS"
mkdir -p "$bundle"
if [ "$sdk-$cfg" = "$MOCK_FAIL" ]; then
 echo 'FakeView.swift:42:7: error: synthetic compile failure'; exit 65
fi
echo '** BUILD SUCCEEDED **' ''')
            calls=root/'calls.txt'
            env=dict(os.environ, PATH=str(bin)+os.pathsep+os.environ['PATH'],MOCK_SWIFT=swift,MOCK_XCODE=xcode,MOCK_SDK=sdk,MOCK_FAIL=fail,MOCK_CALLS=str(calls))
            proc=subprocess.run(['bash',str(root/'Native-Compile-Check.command'),mode],env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=20)
            folders=list((root/'build').glob('native-compile-*')); self.assertEqual(len(folders),1)
            result=folders[0]
            summary=(result/'summary.txt').read_text(); errors=(result/'first-errors.log').read_text()
            if shutil.which('zip'):
                with zipfile.ZipFile(result/'CompileDiagnostics.zip') as z:
                    self.assertIsNone(z.testzip()); self.assertIn('first-errors.log',z.namelist()); self.assertIn('summary.txt',z.namelist())
            return proc.returncode, summary, errors, calls.read_text().splitlines() if calls.exists() else []
    def test_device_checks_debug_and_release(self):
        rc,s,e,c=self.simulate('--device',fail='iphoneos-Release')
        self.assertEqual((rc,c),(1,['iphoneos-Debug','iphoneos-Release']))
        self.assertIn('PASS iphoneos-Debug',s); self.assertIn('FAIL iphoneos-Release',s); self.assertIn('FakeView.swift:42:7: error:',e)
    def test_release_only(self):
        rc,s,e,c=self.simulate('--release'); self.assertEqual((rc,c),(0,['iphoneos-Release'])); self.assertIn('Attempted 1 builds; 0 failed.',s)
    def test_all_attempts_even_after_failure(self):
        rc,s,e,c=self.simulate('--all',fail='iphonesimulator-Debug')
        self.assertEqual((rc,c),(1,['iphonesimulator-Debug','iphonesimulator-Release','iphoneos-Debug','iphoneos-Release']))
        self.assertIn('Attempted 4 builds; 1 failed.',s)
    def test_reject_old_swift_compiler(self):
        rc,s,e,c=self.simulate('--release',swift='5.10',xcode='15.4',sdk='17.5')
        self.assertEqual((rc,c),(2,[])); self.assertIn('Swift 6 or newer compiler',e)
    def test_reject_mismatched_sdk(self):
        rc,s,e,c=self.simulate('--release',sdk='17.5'); self.assertEqual((rc,c),(2,[])); self.assertIn('SDK >= 18',e)
    def test_package_job_independent_of_test_jobs(self):
        y=(ROOT/'.github/workflows/build.yml').read_text()
        job=y.split('  iphoneos-package:\n',1)[1].split('  verify:\n',1)[0]
        self.assertNotIn('needs:',job); self.assertIn('Tools/build_iphoneos.sh',job);self.assertNotIn('NordicMock',job)
        self.assertIn('if: always()',job)

if __name__=='__main__': unittest.main()
