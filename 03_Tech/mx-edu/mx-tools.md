看沐曦GPU型号：
```shell
mx-smi -L
```

刷新GPU的BIOS：
```shell
mx-smi -u mvbios-verson-checksum-file-name.bin
```
【刷新后要重启】

显示GPU整板功耗：
```shell
mx-smi misc --show-board-power-limit
```

设置GPU0的整板功耗为300瓦：
```shell
mx-smi misc --set-board-power-limit 300 -i 0
```

GPU整板功耗相关的帮助：
```shell
mx-smi misc --help | grep power
```
