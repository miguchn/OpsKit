#!/bin/bash

# 检测环境
function check_env_port()
{
  redis_path=$1
  redis_info_path=$redis_path"/bin/redis_info"
  port=$2
  i=$(ss -nutlp|grep :$port)

  if [[ $i == '' ]];then
    if [[ -e $redis_path/bin/redis_info ]];then
      state=$(cat $redis_path/bin/redis_info|grep model |awk -F ":" '{print $2}')
      if [[ $state == "single" ]];then
        echo "已初始化单节点，是否还需要初始化。"
      elif [[ $state == "cluster" ]];then
        echo "已初始化集群，是否还需要初始化。"
      fi
    else
      return 0
    fi
  else
    echo "已存在$port 端口，请检查端口是否可用。"
    exit
  fi
  
}

# 清除数据
function clean_data()
{
  redis_path=$1
  state=$(cat redis_info )
}

# 获取redis端口
function get_redis_port()
{
  return 0 
}

# 检查redis端口
function check_redis_port()
{
  return 0
}



# 检查ip地址是否合格
function check_ipaddr()
{
  echo $1|grep "^[0-9]\{1,3\}\.\([0-9]\{1,3\}\.\)\{2\}[0-9]\{1,3\}$" > /dev/null;
  if [ $? -ne 0 ]
  then
    echo "IP地址必须全部为数字" 
    return 1
  fi
  ipaddr=$1
  a=`echo $ipaddr|awk -F . '{print $1}'`  #以"."分隔，取出每个列的值 
  b=`echo $ipaddr|awk -F . '{print $2}'`
  c=`echo $ipaddr|awk -F . '{print $3}'`
  d=`echo $ipaddr|awk -F . '{print $4}'`
  for num in $a $b $c $d
  do
    if [ $num -gt 255 ] || [ $num -lt 0 ]    #每个数值必须在0-255之间 
    then
      echo $ipaddr"中，字段"$num"错误" 
      return 1
    fi
  done
  return 0
}

# 设置ssh免登
function ssh_set()
{
  ip=$1
  user=$2
  password=$3
  expect <<-EOF
    set timeout 5
    spawn ssh-copy-id -i /$user/.ssh/id_rsa.pub $user@$ip
    expect {
    "yes/no" { send "yes\n";exp_continue }
    "password:" { send "$password\n" }
    }
  interact
  expect eof
EOF
	return 0 
}

