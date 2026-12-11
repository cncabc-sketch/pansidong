package controller

import (
	"github.com/gin-gonic/gin"
	"github.com/mhsanaei/3x-ui/v2/web/service"
)

// Hy2Controller exposes the panel-managed Hysteria2 inbound API.
type Hy2Controller struct {
	BaseController
}

func NewHy2Controller(g *gin.RouterGroup) *Hy2Controller {
	a := &Hy2Controller{}
	g.GET("", a.get)
	g.POST("/update", a.update)
	g.POST("/restart", a.restart)
	g.POST("/regenCert", a.regenCert)
	return a
}

func (a *Hy2Controller) get(c *gin.Context) {
	jsonObj(c, service.GetHy2Status(), nil)
}

func (a *Hy2Controller) update(c *gin.Context) {
	var cfg service.Hy2Config
	if err := c.ShouldBindJSON(&cfg); err != nil {
		jsonMsg(c, "HY2 配置格式不正确", err)
		return
	}
	status, err := service.ApplyHy2Config(cfg)
	jsonMsgObj(c, "HY2 配置已保存并重启生效", status, err)
}

func (a *Hy2Controller) restart(c *gin.Context) {
	status, err := service.RestartHy2Service()
	jsonMsgObj(c, "HY2 服务已重启", status, err)
}

func (a *Hy2Controller) regenCert(c *gin.Context) {
	cfg, err := service.LoadHy2Config()
	if err != nil {
		jsonMsg(c, "HY2 配置读取失败", err)
		return
	}
	if err := service.EnsureHy2Cert(cfg, true); err != nil {
		jsonMsg(c, "HY2 证书生成失败", err)
		return
	}
	status, err := service.ApplyHy2Config(cfg)
	jsonMsgObj(c, "HY2 自签证书已重新生成并重启生效", status, err)
}
