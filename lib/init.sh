# shellcheck shell=sh
# nsw shell 集成
# 由 install.sh 写入「登录 shell 自己会读的那个启动文件」（~/.zshrc / ~/.bashrc /
# ~/.bash_profile / ~/.profile 之一），加载方式是：
#   export NSW_DIR="$HOME/Workspace/nsw"
#   [ -s "$NSW_DIR/lib/init.sh" ] && . "$NSW_DIR/lib/init.sh"
# 本文件必须兼容 POSIX sh 与 zsh（会被交互式 shell 直接 source），因此不使用 bash 特性。

if [ -n "${NSW_DIR:-}" ] && [ -d "$NSW_DIR/bin" ]; then
    case ":${PATH}:" in
        *":$NSW_DIR/bin:"*) ;;
        *) PATH="$NSW_DIR/bin:$PATH"; export PATH ;;
    esac
fi

# ~/.local/bin 是 install.sh 创建软链的位置，同样确保在 PATH 中
if [ -d "$HOME/.local/bin" ]; then
    case ":${PATH}:" in
        *":$HOME/.local/bin:"*) ;;
        *) PATH="$HOME/.local/bin:$PATH"; export PATH ;;
    esac
fi
