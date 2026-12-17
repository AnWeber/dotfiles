
if  (($asdfPlugins[(Ie)kubectl])); then
  if type "kubectl" > /dev/null; then
    source <(kubectl completion zsh)
    if type "complete" > /dev/null; then
      complete -o default -F __start_kubectl k
    fi
    source <(klog completion zsh)
    source <(kenv completion zsh)
  fi
fi


alias k="kubectl"
alias kc=kubectx
alias kubekill="pkill kubectl -9"
