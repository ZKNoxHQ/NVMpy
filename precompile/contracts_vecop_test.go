package vm

import "testing"

func TestVecOpBasicAdd(t *testing.T) {
	r := vecOpKernelGo([]uint32{1, 2, 3, 4, 10, 20, 30, 40}, 4, 2, 2, vecOpAdd, 100)
	if r[0] != 11 || r[1] != 22 || r[2] != 33 || r[3] != 44 {
		t.Fatalf("ADD: expected [11,22,33,44], got %v", r)
	}
}
