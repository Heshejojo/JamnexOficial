"""Rutas de registro, sincronización y administración de dispositivos."""

from django.urls import path

from .views import (
    DeviceConsumptionView,
    DeviceInfoView,
    DeviceIdentityView,
    DeviceNetworkView,
    DeviceRegisterView,
    DeviceRevokeView,
    DeviceStatusView,
    DeviceSimView,
    DeviceSimStatusView,
    DispositivoDetailAPIView,
    DispositivoListCreateAPIView,
)

urlpatterns = [
    path('device/register/', DeviceRegisterView.as_view(), name='device-register'),
    path('device/info/', DeviceInfoView.as_view(), name='device-info'),
    path('device/status/', DeviceStatusView.as_view(), name='device-status'),
    path('device/identity/', DeviceIdentityView.as_view(), name='device-identity'),
    path('device/consumption/', DeviceConsumptionView.as_view(), name='device-consumption'),
    path('device/network/', DeviceNetworkView.as_view(), name='device-network'),
    path('device/sim/', DeviceSimView.as_view(), name='device-sim'),
    path('device/sims/status/', DeviceSimStatusView.as_view(), name='device-sims-status'),
    path('dispositivos/<int:pk>/revoke/', DeviceRevokeView.as_view(), name='device-revoke'),
    path('dispositivos/', DispositivoListCreateAPIView.as_view(), name='dispositivos-list'),
    path('dispositivos/<int:pk>/', DispositivoDetailAPIView.as_view(), name='dispositivos-detail'),
]
