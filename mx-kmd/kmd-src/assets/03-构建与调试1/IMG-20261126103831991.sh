sudo rmmod metax 2>/dev/null || echo "(还没加载)"
sudo insmod ./metaxgpu/metax.ko
lsmod | grep metax
sudo dmesg | tail -20

