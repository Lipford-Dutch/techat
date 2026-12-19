package config

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"golang.org/x/sys/windows"
)

func TestRejectConfiguredBatchWithText(t *testing.T) {
	for _, name := range []string{"agent.cMd", "agent.BAT"} {
		body := strings.Replace(goodAgent, `"sh", "-c", "true"`, `"`+name+`", "--", "{text}"`, 1)
		if p := problemAt(t, server(body), 0600); p.Line != 8 || !strings.Contains(p.Msg, "batch shim") {
			t.Errorf("got %v", p)
		}
	}
}

func TestRejectShimsAndShells(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PATH", dir)
	t.Setenv("PATHEXT", ".CMD;.BAT;.EXE")
	for _, name := range []string{"agent.CmD", "other.bat", "cmd.exe", "powershell.exe", "pwsh.exe"} {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, nil, 0600); err != nil {
			t.Fatal(err)
		}
		for _, program := range []string{path, strings.TrimSuffix(name, filepath.Ext(name))} {
			if _, err := ResolveProgram(program); err == nil {
				t.Errorf("accepted %s", program)
			}
		}
	}
}

func TestBroadTokenACLRefused(t *testing.T) {
	path := write(t, "tcc_test", 0600)
	sd, err := windows.SecurityDescriptorFromString("D:P(A;;FA;;;WD)")
	if err != nil {
		t.Fatal(err)
	}
	acl, _, err := sd.DACL()
	if err != nil {
		t.Fatal(err)
	}
	if err := windows.SetNamedSecurityInfo(path, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION|windows.PROTECTED_DACL_SECURITY_INFORMATION, nil, nil, acl, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := (Server{tokenFile: path}).Token(); err == nil || !strings.Contains(err.Error(), "restrict") {
		t.Fatalf("got %v", err)
	}
}
