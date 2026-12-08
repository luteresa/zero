![](https://static.dingtalk.com/media/lQLPJwYQWwlv0BHNB1DNCsyw42ngWwGiDegKxPwjScFxAQ_2764_1872.png)

  

![](https://static.dingtalk.com/media/lQLPKHy52RQe0RHNB1XNCNiwLuOt_W5BH94KxPwjScFxAA_2264_1877.png)
可以先用3.9.0的驱动包，驱动包包含dkms包的，你们可以自己编译

@张福兴 官网有很多相关的文档，可以先查看一下。原则的安装是，如果当前内核版本和驱动包里面预编译好的ko匹配，则只会直接安装ko，如果不匹配则会自动安装dkms包编译和安装，你也可以用run包命令强制按照dkms包安装。3.10.14是kmd的版本，run包是整个maca包的版本，这个没问题。

make KERNEL_PATH=/lib/modules/$(uname -r)/build clean_dkms

  

make KERNEL_PATH=/lib/modules/$(uname -r)/build PREBUILD_KVER=$(uname -r) -j

gvm是虚拟化的，你们暂时不用，可以试试加个参数只编译gpu的ko：
make KERNEL_PATH=/lib/modules/$(uname -r)/build clean_dkms
make **gpu** KERNEL_PATH=/lib/modules/$(uname -r)/build PREBUILD_KVER=$(uname -r) -j
![[IMG-20261118111751958.png]]


@张福兴 dkms build metax-linux/3.10.14 -k kernel_version，后续可以试试用dkms命令编译，之前给的命令是直接用Makefile方式，但是默认安装run包是没有安装mxgvm驱动包的，所以还需要手动指定gpu这个target。

对的，在任意目录执行都可以，dkms会自动找/usr/src/metax-linux-xxx去make